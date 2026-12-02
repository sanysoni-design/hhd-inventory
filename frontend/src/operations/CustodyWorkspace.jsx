import { useCallback, useEffect, useRef, useState } from 'react';
import { CheckCircle2, Package, RefreshCw, ScanLine, ShieldAlert, Smartphone, Users, Wrench } from 'lucide-react';
import { operationsApi } from './operationsApi.js';

const localDate = () => {
  const d = new Date();
  return [d.getFullYear(), String(d.getMonth() + 1).padStart(2, '0'), String(d.getDate()).padStart(2, '0')].join('-');
};
const when = (value) => value ? new Date(value).toLocaleString('en-IN') : '—';
const human = (value) => String(value || '').replaceAll('_', ' ').replace(/\b\w/g, (c) => c.toUpperCase());

function Stat({ label, value, icon: Icon, tone = 'blue', detail }) {
  return <div className="ol-metric">
    <div className={`ol-metric-icon ol-metric-${tone}`}><Icon size={18}/></div>
    <span>{label}</span><strong>{Number(value || 0).toLocaleString('en-IN')}</strong>
    <small>{detail}</small>
  </div>;
}

export default function CustodyWorkspace({ site, profile, canCollect = false, canView = false, onRefresh }) {
  const [shift, setShift] = useState('A');
  const [workDate] = useState(localDate);
  const [session, setSession] = useState(null);
  const [scanValue, setScanValue] = useState('');
  const [devices, setDevices] = useState([]);
  const [summary, setSummary] = useState({ with_gc: 0, with_ops: 0, custody_pending: 0, ready_to_deploy: 0 });
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');
  const [cameraOpen, setCameraOpen] = useState(false);
  const [cameraError, setCameraError] = useState('');
  const videoRef = useRef(null);

  useEffect(() => {
    if (!cameraOpen) return undefined;
    let active = true;
    let stream = null;
    let frame = null;
    const close = () => {
      if (frame) cancelAnimationFrame(frame);
      if (stream) stream.getTracks().forEach((track) => track.stop());
      if (videoRef.current) videoRef.current.srcObject = null;
    };
    const start = async () => {
      try {
        if (!('BarcodeDetector' in window)) throw new Error('Camera barcode scanning is not supported in this browser. Use a USB/Bluetooth scanner or type the value.');
        if (!navigator.mediaDevices?.getUserMedia) throw new Error('Camera access requires HTTPS and browser permission.');
        const detector = new window.BarcodeDetector({ formats: ['code_128','code_39','ean_13','ean_8','qr_code','upc_a','upc_e','itf'] });
        stream = await navigator.mediaDevices.getUserMedia({ video: { facingMode: { ideal: 'environment' } } });
        if (!active) { stream.getTracks().forEach((track) => track.stop()); return; }
        if (videoRef.current) { videoRef.current.srcObject = stream; await videoRef.current.play(); }
        const scan = async () => {
          if (!active || !videoRef.current) return;
          try {
            const found = await detector.detect(videoRef.current);
            if (found?.[0]?.rawValue) { setScanValue(found[0].rawValue); setCameraOpen(false); return; }
          } catch (e) { setCameraError(e.message || 'Unable to read barcode.'); }
          if (active) frame = requestAnimationFrame(scan);
        };
        scan();
      } catch (e) { setCameraError(e.message || 'Camera could not be started.'); setCameraOpen(false); }
    };
    start();
    return () => { active = false; close(); };
  }, [cameraOpen]);

  const refreshSummary = useCallback(async () => {
    if (!site || !canView) return;
    const result = await operationsApi.getCustodyInventory(site);
    setSummary(result || {});
  }, [site, canView]);

  const refreshSessionDevices = useCallback(async (sessionId) => {
    if (!sessionId) return;
    const rows = await operationsApi.listCustodySessionDevices(sessionId);
    setDevices(Array.isArray(rows) ? rows : []);
  }, []);

  useEffect(() => {
    setSession(null);
    setDevices([]);
    setScanValue('');
    setError('');
    setNotice('');
    refreshSummary().catch((e) => setError(e.message || 'Custody inventory could not be loaded.'));
  }, [site, refreshSummary]);

  const startSession = async () => {
    if (!canCollect) return;
    setBusy(true); setError(''); setNotice('');
    try {
      const result = await operationsApi.openCustodySession(site, shift, workDate);
      setSession(result);
      await refreshSessionDevices(result.id);
      await refreshSummary();
      setNotice(`Shift ${shift} verification session is open. Scan eligible HHD IMEIs.`);
    } catch (e) {
      setError(e.message || 'Unable to start shift custody.');
    } finally { setBusy(false); }
  };


  const closeSession = async () => {
    if (!session?.id || session.status !== 'open') return;
    setBusy(true); setError(''); setNotice('');
    try {
      const result = await operationsApi.closeCustodySession(session.id);
      setSession((current) => ({ ...current, status: result.status, closed_at: result.closed_at }));
      try { await Promise.all([refreshSessionDevices(session.id), refreshSummary()]); } catch { /* The close RPC has already committed. */ }
      setNotice('Shift verification session closed. Any HHD handed to a GC/TL has been returned to Operations by Asset Manager.');
      if (onRefresh) await onRefresh();
    } catch (e) {
      setError(e.message || 'Shift session could not be closed.');
    } finally { setBusy(false); }
  };

  const collectDevice = async (event) => {
    event.preventDefault();
    if (!session?.id || session.status !== 'open' || !scanValue.trim()) return;
    setBusy(true); setError(''); setNotice('');
    try {
      const result = await operationsApi.collectCustodyDevice(site, session.id, scanValue.trim());
      setScanValue('');
      try { await Promise.all([refreshSessionDevices(session.id), refreshSummary()]); } catch { /* Collection has already committed. */ }
      setNotice(`${result.serial} verified for Shift ${session.shift_code}. No device assignment or holder change was created.`);
      if (onRefresh) await onRefresh();
    } catch (e) {
      setError(e.message || 'HHD collection was rejected.');
    } finally { setBusy(false); }
  };

  const resumeAnotherShift = () => {
    setSession(null); setDevices([]); setScanValue(''); setNotice(''); setError('');
  };

  return <div>
    {canView && <div className="ol-metric-grid">
      <Stat label="With GC / TL" value={summary.with_gc} icon={Users} tone="violet" detail="Active GC/TL custody"/>
      <Stat label="With Operations" value={summary.with_ops} icon={Wrench} tone="amber" detail="Non-deployable or exception stock"/>
      <Stat label="Verified, not handed over" value={summary.custody_pending} icon={Smartphone} tone="blue" detail="Custodian scan recorded; no holder change"/>
      <Stat label="Ready to deploy" value={summary.ready_to_deploy} icon={CheckCircle2} tone="blue" detail="STO received or AM takeover completed"/>
    </div>}

    {canCollect && <section className="ol-panel">
      <header className="ol-panel-head"><div><h3>Verify HHD presence</h3><p>Scan with your own login to confirm physical HHD presence for this site, date and shift. Verification does not assign the device to you. Process-wise shift quantity limits are enforced separately.</p></div></header>
      {!session && <div className="ol-form-grid ol-form-compact">
        <label className="ol-field">Shift
          <select value={shift} onChange={(e) => setShift(e.target.value)}>
            <option value="A">Shift A</option><option value="B">Shift B</option><option value="C">Shift C</option>
          </select>
        </label>
        <div className="ol-form-actions"><button className="ol-button ol-button-primary" onClick={startSession} disabled={busy || !site || !workDate}>
          {busy ? 'Opening…' : 'Start / Resume Shift Custody'}
        </button></div>
      </div>}
      {session && <div>
        <div className="ol-alert ol-alert-info">
          {session.status === 'open' ? 'Active session' : 'Closed session'} · <strong>Shift {session.shift_code}</strong> · {session.work_date} · {profile?.full_name || session.employee_id}
          <button type="button" className="ol-text-button" onClick={resumeAnotherShift}>Change shift</button>
        </div>
        {session.status === 'open' && <form className="ol-form-grid" onSubmit={collectDevice}>
          <label className="ol-field">Scan HHD IMEI / Asset Serial
            <div className="ol-custody-scan-row"><input autoFocus autoComplete="off" autoCapitalize="characters" spellCheck="false"
              value={scanValue} onChange={(e) => setScanValue(e.target.value)}
              onKeyDown={(e) => { if (e.key === 'Enter') { e.preventDefault(); collectDevice(e); } }}
              placeholder="Scan barcode using a USB / Bluetooth scanner or type IMEI" required/><button type="button" className="ol-button ol-button-secondary" onClick={() => { setCameraError(''); setCameraOpen((value) => !value); }}><ScanLine size={15}/> Camera</button></div>
            {cameraOpen && <div className="ol-camera-panel"><video ref={videoRef} muted playsInline/><small>Align the HHD barcode in the camera frame.</small><button type="button" onClick={() => setCameraOpen(false)}>Close scanner</button></div>}
            {cameraError && <small className="ol-scan-error">{cameraError}</small>}
            <small>Only a good and working HHD received through STO into Operations, or returned to Operations by Asset Manager, can be verified for this shift.</small>
          </label>
          <div className="ol-form-actions"><button className="ol-button ol-button-primary" type="submit" disabled={busy || !scanValue.trim()}>
            <ScanLine size={16}/> {busy ? 'Verifying…' : 'Verify HHD presence'}
          </button></div>
        </form>}
        {session.status === 'open' && <div className="ol-form-note">A device still held by the previous shift's GC/TL remains blocked until Asset Manager confirms takeover into Operations inventory.</div>}
        {session.status === 'open' && <div className="ol-form-actions"><button className="ol-button ol-button-secondary" type="button" onClick={closeSession} disabled={busy}>Close shift session</button></div>}
        {session.status === 'closed' && <div className="ol-form-note">This shift is closed. Start another shift to collect additional HHDs.</div>}
      </div>}
      {error && <div className="ol-alert ol-alert-error" role="alert">{error}</div>}
      {notice && <div className="ol-alert ol-alert-info" role="status">{notice}</div>}
    </section>}

    {canView && <section className="ol-panel">
      <header className="ol-panel-head"><div><h3>{session ? `Shift ${session.shift_code} verified devices` : 'Custody inventory'}</h3><p>Verification events are separate from physical device holder and stock-position records.</p></div>
        <button className="ol-button ol-button-secondary" onClick={() => { refreshSummary().catch((e) => setError(e.message)); if (session?.id) refreshSessionDevices(session.id).catch((e) => setError(e.message)); }} disabled={busy}><RefreshCw size={14}/> Refresh</button>
      </header>
      {session && <div className="ol-simple-table"><table><thead><tr><th>Asset serial</th><th>IMEI</th><th>Model</th><th>Current status</th><th>Holder</th><th>Collected</th></tr></thead>
        <tbody>{devices.map((d) => {
          const status = d.hoto_status === 'with_gc_tl' ? 'With GC / TL'
            : d.hoto_status === 'returned_to_operations' ? 'Returned to Operations'
            : 'Verified · Not handed over';
          return <tr key={d.verification_event_id || d.serial}><td className="ol-mono">{d.serial}</td><td className="ol-mono">{d.imei || '—'}</td>
            <td>{d.make} {d.model}</td><td><span className={`ol-pill ${d.current_holder_type === 'offroll' ? 'ol-pill-violet' : d.current_holder_type === 'onroll' ? 'ol-pill-info' : 'ol-pill-success'}`}>{status}</span></td>
            <td>{d.current_holder_employee_id || 'Operations inventory'}</td><td>{when(d.assigned_at)}</td></tr>;
        })}</tbody></table>
        {!devices.length && <div className="ol-empty"><Package size={24}/><strong>No HHDs scanned in this shift yet</strong><span>Scan an eligible HHD to record physical presence for this shift.</span></div>}
      </div>}
      {!session && <div className="ol-form-note">Select a shift and start or resume the session to see its scanned devices. The same Custodian may open A, B and C sessions separately.</div>}
    </section>}

    {canView && <section className="ol-panel">
      <header className="ol-panel-head"><div><h3>Shift-wise custody status</h3><p>Counts reflect the latest HOTO holder state and Custodian verification trail.</p></div></header>
      <div className="ol-simple-table"><table><thead><tr><th>Shift</th><th>With GC / TL</th><th>With Operations</th><th>Custody pending</th><th>Ready to deploy</th></tr></thead>
        <tbody>{['A','B','C'].map((code) => { const row = summary.by_shift?.[code] || {}; return <tr key={code}><td><strong>Shift {code}</strong></td><td>{Number(row.with_gc || 0).toLocaleString('en-IN')}</td><td>{Number(row.with_ops || 0).toLocaleString('en-IN')}</td><td>{Number(row.custody_pending || 0).toLocaleString('en-IN')}</td><td>{Number(row.ready_to_deploy || 0).toLocaleString('en-IN')}</td></tr>; })}</tbody>
      </table></div>
      <div className="ol-form-note">STO-received ready pool not yet assigned to a shift: <strong>{Number(summary.sto_ready_pool || 0).toLocaleString('en-IN')}</strong> HHD(s).</div>
    </section>}
    {!canView && <div className="ol-alert ol-alert-info"><ShieldAlert size={16}/> Custody inventory access is not enabled for this account.</div>}
  </div>;
}
