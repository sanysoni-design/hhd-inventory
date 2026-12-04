import { useCallback, useEffect, useRef, useState } from 'react';
import {
  Activity, AlertTriangle, ArrowLeftRight, CheckCircle2, History, Package,
  RefreshCw, ScanLine, ShieldAlert, Smartphone, Users, Wrench
} from 'lucide-react';
import { operationsApi } from './operationsApi.js';

const when = (value) => value ? new Date(value).toLocaleString('en-IN', { timeZone: 'Asia/Kolkata' }) : '—';
const human = (value) => String(value || '').replaceAll('_', ' ').replace(/\b\w/g, (c) => c.toUpperCase());
const statusLabel = (status) => ({
  with_gc: 'With GC / TL',
  ops_pending: 'Operations · Verification pending',
  verified_ready: 'Verified · Ready to deploy',
  damage_inventory: 'Operations Damage Inventory',
  in_transit_site_it: 'In transit to Site IT',
  with_site_it: 'With Site IT',
}[status] || human(status));

function Stat({ label, value, icon: Icon, tone = 'blue', detail }) {
  return <div className="ol-metric">
    <div className={`ol-metric-icon ol-metric-${tone}`}><Icon size={18}/></div>
    <span>{label}</span><strong>{Number(value || 0).toLocaleString('en-IN')}</strong><small>{detail}</small>
  </div>;
}

function Panel({ title, subtitle, action, children }) {
  return <section className="ol-panel">
    <header className="ol-panel-head"><div><h3>{title}</h3>{subtitle && <p>{subtitle}</p>}</div>{action}</header>
    {children}
  </section>;
}
function Field({ label, children }) { return <label className="ol-field"><span>{label}</span>{children}</label>; }
function Button({ children, onClick, disabled, tone = 'primary', type = 'button' }) {
  return <button type={type} className={`ol-button ol-button-${tone}`} onClick={onClick} disabled={disabled}>{children}</button>;
}
function BatchCamera({ onScan, enabled }) {
  const [open, setOpen] = useState(false);
  const [cameraError, setCameraError] = useState('');
  const videoEl = useRef(null);
  const onScanRef = useRef(onScan);
  onScanRef.current = onScan;
  useEffect(() => { if (enabled) setOpen(true); else setOpen(false); }, [enabled]);
  useEffect(() => {
    if (!open) return undefined;
    let active = true, stream = null, frame = null, lastValue = '', lastAt = 0;
    const stop = () => { if (frame) cancelAnimationFrame(frame); if (stream) stream.getTracks().forEach(t => t.stop()); if (videoEl.current) videoEl.current.srcObject = null; };
    const run = async () => {
      try {
        if (!navigator.mediaDevices?.getUserMedia) throw new Error('Camera requires HTTPS and camera permission. Use manual entry or a USB/Bluetooth scanner.');
        if (!('BarcodeDetector' in window)) throw new Error('Automatic barcode recognition is unavailable in this browser. Use manual entry or a USB/Bluetooth scanner.');
        const detector = new window.BarcodeDetector({formats:['code_128','code_39','ean_13','ean_8','qr_code','upc_a','upc_e','itf']});
        stream = await navigator.mediaDevices.getUserMedia({video:{facingMode:{ideal:'environment'}}});
        if (!active) { stream.getTracks().forEach(t=>t.stop()); return; }
        videoEl.current.srcObject = stream; await videoEl.current.play();
        const scan = async () => {
          if (!active || !videoEl.current) return;
          try {
            const found = await detector.detect(videoEl.current), value = found?.[0]?.rawValue?.trim();
            if (value) {
              const now = Date.now();
              if (value !== lastValue || now-lastAt > 1800) { lastValue=value; lastAt=now; onScanRef.current(value); }
            }
          } catch (e) { setCameraError(e.message || 'Barcode scan failed.'); }
          if (active) frame = requestAnimationFrame(scan);
        };
        scan();
      } catch (e) { setCameraError(e.message || 'Camera could not be started.'); setOpen(false); }
    };
    run(); return () => { active=false; stop(); };
  }, [open]);
  return <div className="ol-form-note">
    <button type="button" className="ol-button ol-button-secondary" onClick={()=>{setCameraError('');setOpen(v=>!v);}}><ScanLine size={16}/>{open?'Close camera':'Open camera scanner'}</button>
    {open && <div className="ol-camera-panel"><video ref={videoEl} muted playsInline/><small>Camera stays active for consecutive scans. Move the next barcode into view after each scan.</small></div>}
    {cameraError && <small className="ol-scan-error">{cameraError}</small>}
  </div>;
}

function ScanInput({ value, onChange, placeholder = 'Scan barcode or type value', required = false }) {
  return (
    <div className="ol-scan-control">
      <input value={value} onChange={(event) => onChange(event.target.value)}
        placeholder={placeholder} autoComplete="off" required={required}/>
      <BatchCamera enabled={false} onScan={onChange}/>
    </div>
  );
}

export default function CustodyWorkspace({
  site, profile, canCollect = false, canView = false, canDamage = false, canRepair = false, onRefresh,
}) {
  const [tab, setTab] = useState(canCollect ? 'verify' : canRepair ? 'repair' : 'inventory');
  const [shiftInfo, setShiftInfo] = useState(null);
  const [selectedShift, setSelectedShift] = useState('');
  const [summary, setSummary] = useState({});
  const [devices, setDevices] = useState([]);
  const [events, setEvents] = useState([]);
  const [verifyScan, setVerifyScan] = useState('');
  const [verifyBatch, setVerifyBatch] = useState([]);
  const [verifyNotes, setVerifyNotes] = useState('');
  const [verifyStarted, setVerifyStarted] = useState(false);
  const [verifyConditionConfirmed, setVerifyConditionConfirmed] = useState(false);
  const [swapScan, setSwapScan] = useState('');
  const [swapHolder, setSwapHolder] = useState('');
  const [swapCurrent, setSwapCurrent] = useState(null);
  const [swapNotes, setSwapNotes] = useState('');
  const [damageScan, setDamageScan] = useState('');
  const [damagePhysical, setDamagePhysical] = useState('damaged');
  const [damageFunctional, setDamageFunctional] = useState('not_working');
  const [damageCategory, setDamageCategory] = useState('');
  const [damageNotes, setDamageNotes] = useState('');
  const [repairScan, setRepairScan] = useState('');
  const [repairNotes, setRepairNotes] = useState('');
  const [returnScans, setReturnScans] = useState('');
  const [returnNotes, setReturnNotes] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');

  const refresh = useCallback(async () => {
    if (!site) return;
    const [active, inventory, rows, history] = await Promise.all([
      operationsApi.getActiveShifts(site),
      canView || canCollect || canDamage ? operationsApi.getCustodyInventory(site) : Promise.resolve({}),
      canView || canCollect || canDamage ? operationsApi.listShiftCustodyDevices(site) : Promise.resolve([]),
      canView || canCollect || canDamage ? operationsApi.listCustodyEvents(site, 200) : Promise.resolve([]),
    ]);
    setShiftInfo(active || null);
    setSummary(inventory || {});
    setDevices(Array.isArray(rows) ? rows : []);
    setEvents(Array.isArray(history) ? history : []);
    const activeRows = active?.active_shifts || [];
    setSelectedShift((current) => activeRows.length === 1 ? activeRows[0].code
      : activeRows.some((row) => row.code === current) ? current : '');
  }, [site, canView, canCollect, canDamage]);

  useEffect(() => {
    setError(''); setNotice('');
    refresh().catch((e) => setError(e.message || 'Custody workspace could not be loaded.'));
  }, [refresh]);

  const activeShifts = shiftInfo?.active_shifts || [];
  const act = async (fn, successMessage) => {
    setBusy(true); setError(''); setNotice('');
    let result;
    try {
      result = await fn();
      setNotice(typeof successMessage === 'function' ? successMessage(result) : successMessage);
      try {
        await refresh();
        if (onRefresh) await onRefresh();
      } catch (refreshError) {
        setError(`Transaction recorded, but the screen could not refresh: ${refreshError.message || 'refresh failed'}`);
      }
      return result;
    } catch (e) {
      setError(e.message || 'The operation could not be completed.');
      return null;
    } finally { setBusy(false); }
  };

  const addVerifyScan = (raw) => {
    const value=String(raw||'').trim();
    if (!value) return;
    setVerifyBatch(rows => rows.some(x=>x.scan.toUpperCase()===value.toUpperCase()) ? rows : [...rows,{scan:value,status:'queued'}]);
    setVerifyScan('');
    setError('');
    setNotice(`${value} added to verification batch.`);
  };
  const verify = async (e) => {
    e.preventDefault();
    if (verifyScan.trim()) addVerifyScan(verifyScan);
    const pending=[...verifyBatch];
    if (verifyScan.trim() && !pending.some(x=>x.scan.toUpperCase()===verifyScan.trim().toUpperCase())) pending.push({scan:verifyScan.trim(),status:'queued'});
    if (!pending.length) return setError('Scan or enter at least one HHD first.');
    if (!selectedShift) return setError('Select an active shift before submitting the batch.');
    if (!verifyConditionConfirmed) return setError('Confirm that every device in this batch is physically Good and functionally Working.');
    setBusy(true); setError(''); setNotice('');
    let completed=0, failures=[];
    for (const row of pending) {
      try {
        const result=await operationsApi.verifyCustodianHhd(site,row.scan,selectedShift,verifyNotes);
        completed++;
        setVerifyBatch(rows=>rows.filter(x=>x.scan.toUpperCase()!==row.scan.toUpperCase()));
        if (result?.status==='already_verified') failures.push(`${row.scan}: already verified`);
      } catch(err) { failures.push(`${row.scan}: ${err.message||'rejected'}`); }
    }
    setVerifyScan('');
    setVerifyConditionConfirmed(false);
    setBusy(false);
    if (completed) {
      setNotice(`${completed} device(s) processed successfully.${failures.length? ' '+failures.join(' | '):''}`);
      try { await refresh(); if(onRefresh) await onRefresh(); } catch {}
    }
    if (failures.length && !completed) setError(failures.join(' | '));
    else if (failures.length) setError(`Some scans need attention: ${failures.join(' | ')}`);
  };

  const lookupSwapDevice = async () => {
    if (!swapScan.trim()) return setError('Scan HHD IMEI / Serial first.');
    setBusy(true); setError(''); setNotice('');
    try {
      const result = await operationsApi.resolveHotoDevice(swapScan.trim(), site, 'mid_shift_swap');
      if (!result?.valid || !result.current_holder?.employee_id) throw new Error(result?.reason || 'No active GC / TL holder was found for this HHD.');
      setSwapCurrent(result.current_holder);
      setNotice(`${result.device?.serial || swapScan} is currently with ${result.current_holder.employee_name || result.current_holder.employee_id}. Scan the receiving GC / TL.`);
    } catch (e) { setError(e.message || 'HHD lookup failed.'); }
    finally { setBusy(false); }
  };

  const swap = async (e) => {
    e.preventDefault();
    if (!swapCurrent?.employee_id) return setError('Scan and validate the HHD first.');
    if (!swapHolder.trim()) return setError('Scan receiving GC / TL ID.');
    setBusy(true); setError(''); setNotice('');
    try {
      const validation = await operationsApi.validateHotoWorker(swapHolder.trim().toUpperCase(), site, 'mid_shift_swap');
      if (!validation?.valid || !validation?.available) throw new Error(validation?.reason || `${swapHolder} is not active and available in the site HR master.`);
      const result = await operationsApi.custodianMidShiftSwap(site, swapScan.trim(), validation.worker.employee_id, swapNotes);
      setNotice(`Swap completed. ${result.from_employee_id} → ${result.to_employee_id}; original Shift ${result.shift_code} and business date ${result.shift_business_date} retained.`);
      setSwapScan(''); setSwapHolder(''); setSwapCurrent(null); setSwapNotes('');
      await refresh(); if (onRefresh) await onRefresh();
    } catch (e2) { setError(e2.message || 'Mid-shift swap was rejected.'); }
    finally { setBusy(false); }
  };

  const reportDamage = async (e) => {
    e.preventDefault();
    if (!damageScan.trim()) return setError('Scan HHD IMEI / Serial first.');
    if (damagePhysical === 'good' && damageFunctional === 'working') return setError('Select a damaged or non-working condition.');
    const result = await act(() => operationsApi.reportCustodianDamage(site, damageScan.trim(), damagePhysical, damageFunctional, damageCategory, damageNotes),
      (r) => `${r.serial} moved to Operations Damage Inventory. Any active GC / TL assignment was closed and the verification cycle invalidated.`);
    if (result) { setDamageScan(''); setDamageCategory(''); setDamageNotes(''); }
  };

  const markRepaired = async (e) => {
    e.preventDefault();
    if (!repairScan.trim()) return setError('Scan HHD IMEI / Serial first.');
    const result = await act(() => operationsApi.markSiteItRepaired(site, repairScan.trim(), repairNotes),
      (r) => `${r.serial} marked Good + Working in Site IT. Create an IT-to-Operations repair return STO next.`);
    if (result) { setRepairScan(''); setRepairNotes(''); }
  };

  const createRepairReturn = async (e) => {
    e.preventDefault();
    const scans = returnScans.split(/[\\n,;]+/).map((value) => value.trim()).filter(Boolean);
    if (!scans.length) return setError('Scan or enter at least one repaired HHD.');
    const result = await act(() => operationsApi.createSiteItRepairReturn(site, scans, returnNotes),
      (r) => `${r.sto_number} dispatched from Site IT to Operations for ${r.device_count} HHD(s). Receive each device against the STO; Custodian verification is required after receipt.`);
    if (result) { setReturnScans(''); setReturnNotes(''); }
  };

  return <div>
    {canView && <div className="ol-metric-grid">
      <Stat label="With GC / TL" value={summary.with_gc} icon={Users} tone="violet" detail="Active Asset Manager HOTO assignments"/>
      <Stat label="Verification pending" value={summary.verification_pending} icon={Smartphone} tone="amber" detail="Operations stock awaiting Custodian scan"/>
      <Stat label="Ready to deploy" value={summary.ready_to_deploy} icon={CheckCircle2} tone="blue" detail="Verified current operating cycle"/>
      <Stat label="Damage inventory" value={summary.damage_inventory} icon={Wrench} tone="red" detail="Quarantined / maintenance in Operations"/>
      <Stat label="With Site IT" value={summary.with_site_it} icon={Package} tone="violet" detail="Awaiting diagnosis / repair"/>
      <Stat label="In transit to Site IT" value={summary.in_transit_to_site_it} icon={Package} tone="violet" detail="STO repair movement"/>
    </div>}

    <div className="ol-tabs" role="tablist" aria-label="HHD custody operations">
      {canCollect && <>
        <button type="button" className={tab === 'verify' ? 'active' : ''} onClick={() => setTab('verify')}><ScanLine size={15}/> Physical verification</button>
        <button type="button" className={tab === 'swap' ? 'active' : ''} onClick={() => setTab('swap')}><ArrowLeftRight size={15}/> Mid-shift swap</button>
      </>}
      {(canCollect || canDamage) && <button type="button" className={tab === 'damage' ? 'active' : ''} onClick={() => setTab('damage')}><Wrench size={15}/> Damage report</button>}
      {(canRepair) && <button type="button" className={tab === 'repair' ? 'active' : ''} onClick={() => setTab('repair')}><Package size={15}/> Site IT repair</button>}
      {canView && <button type="button" className={tab === 'inventory' ? 'active' : ''} onClick={() => setTab('inventory')}><Activity size={15}/> Inventory & history</button>}
    </div>

    {canCollect && <section className="ol-panel">
      <header className="ol-panel-head"><div><h3>Server shift context</h3><p>Database time · {shiftInfo?.timezone || 'Asia/Kolkata'} · {shiftInfo?.local_time || 'Loading server time…'}</p></div>
        <button className="ol-button ol-button-secondary" type="button" onClick={() => refresh().catch((e) => setError(e.message))} disabled={busy}><RefreshCw size={14}/> Refresh</button>
      </header>
      {!verifyStarted ? <div className="ol-form-grid ol-form-compact">
        <label className="ol-field">Select verification shift
          <select value={selectedShift} onChange={(e) => setSelectedShift(e.target.value)} disabled={activeShifts.length===1}>
            <option value="">{activeShifts.length>1?'Select active shift':activeShifts.length===1?'Auto-selected':'No active shift'}</option>
            {activeShifts.map(s=><option key={s.code} value={s.code}>Shift {s.code} · {s.start}–{s.end}</option>)}
          </select>
        </label>
        <div className="ol-form-note">{activeShifts.length===1?'Only one shift is active; it has been auto-selected.':activeShifts.length>1?'Multiple shifts overlap. Select the shift for this verification batch.':'No active shift is available.'}</div>
        <div className="ol-form-actions"><Button disabled={!selectedShift||busy} onClick={()=>setVerifyStarted(true)}>Continue to scanning</Button></div>
      </div> : <div className="ol-form-actions"><strong>Selected: Shift {selectedShift}</strong><Button tone="secondary" onClick={()=>{setVerifyStarted(false);setVerifyBatch([]);setVerifyScan('');}}>Change shift</Button></div>}
    </section>}

    {tab === 'verify' && canCollect && verifyStarted && <Panel title="Custodian physical verification" subtitle="Scan HHDs after they are physically back in unheld Operations inventory. Scans are queued and processed together when submitted.">
      <form className="ol-form-grid" onSubmit={verify}>
        <Field label="Scan HHD IMEI / Asset Serial">
          <input autoFocus value={verifyScan} onChange={e=>setVerifyScan(e.target.value)} onKeyDown={e=>{if(e.key==='Enter'){e.preventDefault();addVerifyScan(verifyScan);}}} placeholder="Scan barcode or type IMEI / serial, then press Enter" autoComplete="off" autoCapitalize="characters" spellCheck="false"/>
        </Field>
        <BatchCamera enabled={verifyStarted} onScan={addVerifyScan}/>
        <label className="ol-field"><span>Condition confirmation</span><span><input type="checkbox" checked={verifyConditionConfirmed} onChange={e=>setVerifyConditionConfirmed(e.target.checked)}/> I physically checked every device in this batch: Physical condition is Good and functional condition is Working.</span></label>
        <Field label="Verification remarks (optional)"><input value={verifyNotes} onChange={e=>setVerifyNotes(e.target.value)} placeholder="Physical check / observed condition"/></Field>
        <div className="ol-form-note"><strong>Batch · {verifyBatch.length} device(s)</strong>{verifyBatch.map((row,i)=><div key={row.scan} className="ol-sto-scan-item"><span>{i+1}. {row.scan}</span><button type="button" onClick={()=>setVerifyBatch(v=>v.filter(x=>x.scan!==row.scan))}>Remove</button></div>)}</div>
        <div className="ol-form-actions"><Button type="submit" disabled={busy||(!verifyBatch.length&&!verifyScan.trim())||!verifyConditionConfirmed}>{busy?'Submitting…':`Submit batch (${verifyBatch.length+(verifyScan.trim()?1:0)})`}</Button></div>
      </form>
      <div className="ol-form-note">Camera remains open for consecutive scans. Manual entry and USB/Bluetooth scanners are also supported. The system reports individual failures without discarding successful scans.</div>
    </Panel>}

    {tab === 'swap' && canCollect && <Panel title="Custodian-only mid-shift swap" subtitle="The existing deployment shift and business date are inherited. No new shift is selected and no new verification cycle is opened.">
      <form className="ol-form-grid" onSubmit={swap}>
        <Field label="Scan HHD IMEI / Asset Serial"><ScanInput value={swapScan} onChange={(v) => { setSwapScan(v); setSwapCurrent(null); }} placeholder="Scan HHD currently with GC / TL" required/></Field>
        <div className="ol-form-actions"><Button type="button" tone="secondary" onClick={lookupSwapDevice} disabled={busy || !swapScan.trim()}>Find current holder</Button></div>
        {swapCurrent && <div className="ol-alert ol-alert-info"><strong>Current holder:</strong> {swapCurrent.employee_name || swapCurrent.employee_id} · {swapCurrent.employee_id}</div>}
        <Field label="Scan receiving GC / TL ID"><ScanInput value={swapHolder} onChange={setSwapHolder} placeholder="Scan active GC / TL ID" required/></Field>
        <Field label="Swap remarks (optional)"><input value={swapNotes} onChange={(e) => setSwapNotes(e.target.value)} placeholder="Reason for mid-shift swap"/></Field>
        <div className="ol-form-actions"><Button type="submit" disabled={busy || !swapCurrent || !swapHolder.trim()}>Confirm mid-shift swap</Button></div>
      </form>
    </Panel>}

    {tab === 'damage' && (canCollect || canDamage) && <Panel title="Operations Damage Inventory" subtitle="Physically scan an HHD from an Operations stage. The system closes any active GC / TL assignment and quarantines the asset while retaining prior holder and shift history.">
      <form className="ol-form-grid" onSubmit={reportDamage}>
        <Field label="Scan HHD IMEI / Asset Serial"><ScanInput value={damageScan} onChange={setDamageScan} placeholder="Scan damaged / non-working HHD" required/></Field>
        <Field label="Physical condition"><select value={damagePhysical} onChange={(e) => setDamagePhysical(e.target.value)}><option value="damaged">Damaged</option><option value="unknown">Unknown</option><option value="good">Good</option></select></Field>
        <Field label="Functional condition"><select value={damageFunctional} onChange={(e) => setDamageFunctional(e.target.value)}><option value="not_working">Not working</option><option value="working">Working</option><option value="unknown">Unknown</option></select></Field>
        <Field label="Damage category"><select value={damageCategory} onChange={(e) => setDamageCategory(e.target.value)}><option value="">Select category</option>{['Screen / display','Touch / keypad','Scanner / lens','Battery / charging','Casing / physical','Connectivity','Software / application','Other'].map((v) => <option key={v}>{v}</option>)}</select></Field>
        <Field label="Damage remarks"><input value={damageNotes} onChange={(e) => setDamageNotes(e.target.value)} placeholder="Describe damage / issue" required/></Field>
        <div className="ol-form-actions"><Button type="submit" disabled={busy || !damageScan.trim() || (damagePhysical === 'good' && damageFunctional === 'working')}>Move to Damage Inventory</Button></div>
      </form>
    </Panel>}

    {tab === 'repair' && canRepair && <div className="ol-two-col">
      <Panel title="Record Site IT repair" subtitle="Mark the physically repaired device as Good + Working in Site IT. It remains in IT until returned through STO.">
        <form className="ol-form-grid" onSubmit={markRepaired}>
          <Field label="Scan HHD IMEI / Asset Serial"><ScanInput value={repairScan} onChange={setRepairScan} placeholder="Scan device in Site IT repair inventory" required/></Field>
          <Field label="Repair remarks"><input value={repairNotes} onChange={(e) => setRepairNotes(e.target.value)} placeholder="Repair / diagnostics completed"/></Field>
          <div className="ol-form-actions"><Button type="submit" disabled={busy || !repairScan.trim()}>Mark repaired</Button></div>
        </form>
      </Panel>
      <Panel title="Dispatch repaired HHDs to Operations" subtitle="Creates a device-level IT-to-Operations repair-return STO. Operations must scan receipt; Custodian verification is mandatory afterward.">
        <form className="ol-form-grid" onSubmit={createRepairReturn}>
          <Field label="Scan repaired HHDs (one per line)"><textarea rows={5} value={returnScans} onChange={(e) => setReturnScans(e.target.value)} placeholder="Scan / enter each HHD Serial or IMEI on a new line" required/></Field>
          <Field label="Return remarks"><input value={returnNotes} onChange={(e) => setReturnNotes(e.target.value)} placeholder="Repair return reference"/></Field>
          <div className="ol-form-actions"><Button type="submit" disabled={busy || !returnScans.trim()}>Create repair return STO</Button></div>
        </form>
      </Panel>
    </div>}

    {tab === 'inventory' && canView && <>
      <Panel title="Operations shift inventory" subtitle="All HHDs across A/B/C; deployment shift, verification context and previous deployment are kept separate.">
        <div className="ol-simple-table"><table><thead><tr><th>HHD Serial</th><th>IMEI</th><th>Status</th><th>Deployment shift</th><th>Verification shift</th><th>Current holder</th><th>Physical / functional</th><th>Repair status</th><th>Repair STO</th></tr></thead>
          <tbody>{devices.map((d) => <tr key={d.serial}><td className="ol-mono">{d.serial}</td><td className="ol-mono">{d.imei || '—'}</td>
            <td><span className="ol-pill ol-pill-info">{statusLabel(d.status)}</span></td>
            <td>{d.deployment_shift_code || d.previous_deployment_shift_code || '—'}</td><td>{d.verification_shift_code || '—'}</td>
            <td>{d.holder_name || d.holder_employee_id || 'Operations inventory'}</td><td>{human(d.physical_condition)} / {human(d.functional_condition)}</td><td>{human(d.repair_status) || '—'}</td><td>{d.outgoing_sto_id || d.return_sto_id || '—'}</td></tr>)}</tbody>
        </table>{!devices.length && <div className="ol-empty"><Package size={24}/><strong>No HHD records found at this site</strong></div>}</div>
      </Panel>
      <Panel title="Custody & verification audit trail" subtitle="Server-recorded, append-only transaction history." action={<span className="ol-form-note">{events.length} events</span>}>
        <div className="ol-simple-table"><table><thead><tr><th>Time</th><th>HHD</th><th>Event</th><th>From</th><th>To</th><th>Reference</th></tr></thead>
          <tbody>{events.map((row) => <tr key={row.id}><td>{when(row.created_at)}</td><td className="ol-mono">{row.serial}</td><td>{human(row.event_type)}</td><td>{row.from_employee_id || '—'}</td><td>{row.to_employee_id || '—'}</td><td>{row.reference_type || '—'} {row.reference_id || ''}</td></tr>)}</tbody>
        </table>{!events.length && <div className="ol-empty"><History size={24}/><strong>No custody or verification events yet</strong></div>}</div>
      </Panel>
    </>}
    {error && <div className="ol-alert ol-alert-error" role="alert"><AlertTriangle size={16}/>{error}</div>}
    {notice && <div className="ol-alert ol-alert-info" role="status"><CheckCircle2 size={16}/>{notice}</div>}
  </div>;
}
