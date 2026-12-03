import { useEffect, useRef, useState } from 'react';
import {
  ArrowLeft, ArrowRight, AlertTriangle, BadgeCheck, Building2, Camera, CheckCircle2,
  ChevronRight, Package, RefreshCw, ScanLine, ShieldAlert, UserRound,
} from 'lucide-react';
import { operationsApi } from './operationsApi.js';
import './hoto-wizard.css';

const localDate = () => {
  const d = new Date();
  return [d.getFullYear(), String(d.getMonth() + 1).padStart(2, '0'), String(d.getDate()).padStart(2, '0')].join('-');
};
const text = (value) => String(value ?? '').trim();
const pretty = (value) => String(value || '').replaceAll('_', ' ').replace(/\b\w/g, (c) => c.toUpperCase());

function HotoScanField({ id, label, value, onChange, placeholder, onSubmit, onScan, busy, autoOpen = true }) {
  const [cameraOpen, setCameraOpen] = useState(false);
  const [cameraError, setCameraError] = useState('');
  const inputRef = useRef(null);
  const videoRef = useRef(null);
  const changeRef = useRef(onChange);
  const scanRef = useRef(onScan);
  changeRef.current = onChange;
  scanRef.current = onScan;

  useEffect(() => {
    inputRef.current?.focus();
    if (autoOpen) setCameraOpen(true);
  }, [id, autoOpen]);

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
        if (!navigator.mediaDevices?.getUserMedia) throw new Error('Camera requires HTTPS and camera permission. Use manual entry or a USB/Bluetooth scanner if camera access is unavailable.');
        const detector = ('BarcodeDetector' in window) ? new window.BarcodeDetector({ formats: ['code_128', 'code_39', 'ean_13', 'ean_8', 'qr_code', 'upc_a', 'upc_e', 'itf'] }) : null;
        stream = await navigator.mediaDevices.getUserMedia({ video: { facingMode: { ideal: 'environment' } } });
        if (!active) { stream.getTracks().forEach((track) => track.stop()); return; }
        if (videoRef.current) {
          videoRef.current.srcObject = stream;
          await videoRef.current.play();
        }
        if (!detector) { setCameraError('Camera is active. Automatic barcode recognition is not supported by this browser; enter the value below or use a USB/Bluetooth scanner.'); return; }
        const scan = async () => {
          if (!active || !videoRef.current) return;
          try {
            const found = await detector.detect(videoRef.current);
            if (found?.[0]?.rawValue) {
              changeRef.current(found[0].rawValue);
              setCameraOpen(false);
              scanRef.current?.(found[0].rawValue);
              return;
            }
          } catch (error) {
            setCameraError(error.message || 'Could not read this barcode.');
          }
          if (active) frame = requestAnimationFrame(scan);
        };
        scan();
      } catch (error) {
        setCameraError(error.message || 'Camera could not be started.');
        setCameraOpen(false);
      }
    };
    start();
    return () => { active = false; close(); };
  }, [cameraOpen]);

  return (
    <div className="hw-scan">
      <label htmlFor={id}>{label}</label>
      <div className="hw-scan-wrap">
        <ScanLine size={21} aria-hidden="true"/>
        <input
          ref={inputRef}
          id={id}
          value={value}
          onChange={(event) => onChange(event.target.value)}
          onKeyDown={(event) => { if (event.key === 'Enter') { event.preventDefault(); onSubmit(); } }}
          placeholder={placeholder}
          autoComplete="off"
          autoCapitalize="characters"
          spellCheck="false"
          disabled={busy}
        />
        <button type="button" className="hw-camera" onClick={() => { setCameraError(''); setCameraOpen((current) => !current); }} aria-label="Open camera barcode scanner">
          <Camera size={18}/>
        </button>
      </div>
      <p>Scan the barcode or type the ID manually. A USB/Bluetooth scanner can enter the value directly.</p>
      {cameraOpen && <div className="hw-camera-panel"><video ref={videoRef} muted playsInline/><span>Align the barcode in the camera frame.</span><button type="button" onClick={() => setCameraOpen(false)}>Close scanner</button></div>}
      {cameraError && <div className="hw-field-error">{cameraError}</div>}
    </div>
  );
}

function StepProgress({ steps, active }) {
  return <div className="hw-progress" aria-label={`Step ${active + 1} of ${steps.length}`}>
    {steps.map((step, index) => <div key={step} className="hw-progress-step">
      <span className={index <= active ? 'active' : ''}>{index < active ? '✓' : index + 1}</span>
      <small>{step}</small>
    </div>)}
  </div>;
}

function SummaryRow({ label, value }) {
  return <div className="hw-summary-row"><span>{label}</span><strong>{value || '—'}</strong></div>;
}

function ConditionPicker({ physical, functional, onPhysical, onFunctional, notes, onNotes }) {
  return <div className="hw-condition">
    <div className="hw-condition-grid">
      <fieldset>
        <legend>Physical condition</legend>
        {['good', 'damaged'].map((value) => <label key={value} className={physical === value ? 'selected' : ''}>
          <input type="radio" name="hoto-physical" value={value} checked={physical === value} onChange={() => onPhysical(value)}/>
          <span>{pretty(value)}</span>
        </label>)}
      </fieldset>
      <fieldset>
        <legend>Functional condition</legend>
        {['working', 'not_working'].map((value) => <label key={value} className={functional === value ? 'selected' : ''}>
          <input type="radio" name="hoto-functional" value={value} checked={functional === value} onChange={() => onFunctional(value)}/>
          <span>{pretty(value)}</span>
        </label>)}
      </fieldset>
    </div>
    <label className="hw-notes">Remarks <span>Optional</span>
      <textarea value={notes} onChange={(event) => onNotes(event.target.value)} rows={2} placeholder="Add a short note only when required"/>
    </label>
  </div>;
}

export default function HotoWizard({ site, onComplete, canTakeover = false }) {
  const [screen, setScreen] = useState('shift');
  const [shift, setShift] = useState('');
  const [shiftInfo, setShiftInfo] = useState(null);
  const [flow, setFlow] = useState('');
  const [worker, setWorker] = useState(null);
  const [toWorker, setToWorker] = useState(null);
  const [device, setDevice] = useState(null);
  const [currentHolder, setCurrentHolder] = useState(null);
  const [workerScan, setWorkerScan] = useState('');
  const [deviceScan, setDeviceScan] = useState('');
  const [targetScan, setTargetScan] = useState('');
  const [physical, setPhysical] = useState('good');
  const [functional, setFunctional] = useState('working');
  const [notes, setNotes] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');
  const [dialog, setDialog] = useState(null);
  const [overrideForm, setOverrideForm] = useState({ employee_id: '', employee_name: '', worker_type: 'GC', reason: '' });
  const [success, setSuccess] = useState(null);

  useEffect(() => {
    let alive = true;
    setScreen('shift');
    setShift('');
    setShiftInfo(null);
    setFlow('');
    setWorker(null);
    setToWorker(null);
    setDevice(null);
    setCurrentHolder(null);
    setWorkerScan('');
    setDeviceScan('');
    setTargetScan('');
    setError('');
    setNotice('');
    operationsApi.getActiveShifts(site).then((result) => {
      if (!alive) return;
      setShiftInfo(result || null);
      const active = result?.active_shifts || [];
      if (active.length === 1) { setShift(active[0].code); setScreen('process'); }
    }).catch((e) => { if (alive) fail(e.message || 'Server shift information could not be loaded.'); });
    return () => { alive = false; };
  }, [site]);

  const fail = (message) => {
    setError(message || 'The HOTO action could not be completed.');
    setNotice('');
  };
  const clearMessages = () => { setError(''); setNotice(''); };

  const resetTransaction = () => {
    setFlow('');
    setWorker(null);
    setToWorker(null);
    setDevice(null);
    setCurrentHolder(null);
    setWorkerScan('');
    setDeviceScan('');
    setTargetScan('');
    setPhysical('good');
    setFunctional('working');
    setNotes('');
    setError('');
    setNotice('');
    setDialog(null);
    setSuccess(null);
    const active = shiftInfo?.active_shifts || [];
    setShift(active.length === 1 ? active[0].code : shift);
    setScreen('process');
  };

  const startFlow = (nextFlow) => {
    if (nextFlow === 'handover' && !shift) return fail('Select a shift that is active on the server before starting HOTO.');
    if (nextFlow === 'takeover' && !canTakeover) return fail('Only an authorized Asset Manager can perform takeover.');
    if (!['handover', 'takeover'].includes(nextFlow)) return fail('This action is not available in the Asset Manager HOTO workflow.');
    clearMessages();
    setFlow(nextFlow);
    setWorker(null);
    setToWorker(null);
    setDevice(null);
    setCurrentHolder(null);
    setWorkerScan('');
    setDeviceScan('');
    setTargetScan('');
    setPhysical('good');
    setFunctional('working');
    setNotes('');
    setScreen(nextFlow === 'handover' ? 'handover-worker' : 'device');
  };

  const validateWorker = async (rawId, target = false) => {
    const employeeId = text(rawId).toUpperCase();
    if (!employeeId) return fail('Scan or enter the GC / TL ID first.');
    setBusy(true);
    clearMessages();
    try {
      const result = await operationsApi.validateHotoWorker(employeeId, site, target ? 'mid_shift_swap' : 'handover');
      if (result?.valid && result?.available) {
        const candidate = { ...result.worker, manual_override: false };
        if (target) {
          if (currentHolder?.employee_id && candidate.employee_id?.toUpperCase() === currentHolder.employee_id.toUpperCase()) {
            fail('The receiving GC / TL is already the current holder. Scan a different GC / TL ID.');
            return;
          }
          setToWorker(candidate);
          setScreen('condition');
        } else {
          setWorker(candidate);
          setScreen('handover-device');
        }
        clearMessages();
      } else if (result?.valid && !result?.available) {
        const held = result.active_device || {};
        fail(`${result.worker?.employee_name || employeeId} is already holding another HHD (${held.serial || held.device_serial || 'device'}). One GC / TL can hold only one HHD at a time.`);
      } else {
        setOverrideForm({ employee_id: employeeId, employee_name: '', worker_type: 'GC', reason: '' });
        setDialog({ type: target ? 'override-target' : 'override-handover', title: 'GC / TL not found in HR master', message: result?.reason || `ID ${employeeId} is not an active record in the HR master for this site.` });
      }
    } catch (error) {
      fail(error.message || 'GC / TL validation failed.');
    } finally {
      setBusy(false);
    }
  };

  const acceptManualOverride = () => {
    const id = text(overrideForm.employee_id).toUpperCase();
    const name = text(overrideForm.employee_name);
    const reason = text(overrideForm.reason);
    const type = overrideForm.worker_type;
    if (!id || !name || !reason || !['GC', 'TL'].includes(type)) {
      fail('Enter the GC / TL ID, full name, worker type and override reason.');
      return;
    }
    const candidate = {
      employee_id: id,
      employee_name: name,
      worker_type: type,
      site_code: site,
      process: null,
      manual_override: true,
      override_reason: reason,
    };
    const target = dialog?.type === 'override-target';
    if (target) {
      if (currentHolder?.employee_id && id.toUpperCase() === currentHolder.employee_id.toUpperCase()) {
        fail('The receiving GC / TL cannot be the same person as the current holder.');
        return;
      }
      setToWorker(candidate);
      setScreen('condition');
    } else {
      setWorker(candidate);
      setScreen('handover-device');
    }
    setDialog(null);
    clearMessages();
  };

  const resolveDevice = async (rawValue, action) => {
    const scanValue = text(rawValue);
    if (!scanValue) return fail('Scan or enter the HHD IMEI / barcode first.');
    setBusy(true);
    clearMessages();
    try {
      const result = await operationsApi.resolveHotoDevice(scanValue, site, action);
      if (!result?.valid) {
        fail(result?.reason || 'HHD validation failed. Check the barcode and site.');
        return;
      }
      setDevice(result.device || result);
      setCurrentHolder(result.current_holder || null);
      if (action === 'handover') {
        if (result.requires_swap) {
          fail(`This HHD is currently held by ${result.current_holder?.employee_name || result.current_holder?.employee_id || 'another GC / TL'}. Asset Manager cannot perform a mid-shift swap. Ask the Custodian to complete the swap from the Custodian workspace.`);
          return;
        }
        await submitTransaction({ device: result.device || result });
      } else if (action === 'takeover') {
        setScreen('takeover-holder');
      }
      clearMessages();
    } catch (error) {
      fail(error.message || 'HHD validation failed.');
    } finally {
      setBusy(false);
    }
  };

  const validateTakeoverHolder = async (rawId) => {
    const scannedId = text(rawId).toUpperCase();
    const recordedEmployeeId = text(currentHolder?.employee_id).toUpperCase();
    if (!scannedId) return fail('Scan or enter the current GC / TL Employee ID or Valinor ID.');
    if (!recordedEmployeeId) return fail('The recorded HHD holder has no canonical Employee ID. Ask the Asset Manager to verify the HR master.');

    setBusy(true);
    clearMessages();
    try {
      // Resolve the canonical holder from the site-scoped HR master.
      // Employee ID remains the canonical HOTO identity; Valinor ID is an accepted scan alias.
      const workers = await operationsApi.listOffrollWorkers(site);
      const holder = (Array.isArray(workers) ? workers : []).find(
        (worker) => text(worker.employee_id).toUpperCase() === recordedEmployeeId
      );
      if (!holder) {
        fail('The recorded HHD holder could not be matched to the current site HR master. Refresh HR data or contact the Asset Manager.');
        return;
      }
      const acceptedIds = [
        text(holder.employee_id).toUpperCase(),
        text(holder.valinor_id).toUpperCase(),
      ].filter(Boolean);
      if (!acceptedIds.includes(scannedId)) {
        fail('GC / TL ID does not match the current recorded HHD holder. Scan either their Employee ID or Valinor ID.');
        return;
      }
      setTargetScan(scannedId);
      await submitTransaction({ device, holderVerified: true });
    } catch (error) {
      fail(error.message || 'Unable to verify the current holder against the HR master.');
    } finally {
      setBusy(false);
    }
  };

  const submitTransaction = async (context = {}) => {
    const activeDevice = context.device || device;
    const activeWorker = context.worker || worker;
    const activePhysical = activeDevice?.physical_condition;
    const activeFunctional = activeDevice?.functional_condition;
    if (!activeDevice?.serial) return fail('Device validation is required before confirmation.');
    if (flow === 'handover' && !activeWorker) return fail('GC / TL validation is required before handover.');
    if (flow === 'handover' && !shift) return fail('Select one of the shifts currently active on the server.');
    if (!['good', 'damaged'].includes(activePhysical) || !['working', 'not_working'].includes(activeFunctional)) {
      return fail('The HHD condition is missing from the verified device record. Refresh device validation before continuing.');
    }
    if (flow === 'handover' && (activePhysical !== 'good' || activeFunctional !== 'working')) {
      return fail('Only Good + Working HHDs can be deployed. Report damaged or non-working HHDs to Operations Damage Inventory.');
    }
    setBusy(true);
    clearMessages();
    try {
      if (flow === 'takeover') {
        await operationsApi.takeoverHotoToOperations({
          device_serial: activeDevice.serial, site_code: site, shift_code: null, shift_date: null,
          physical_condition: activePhysical, functional_condition: activeFunctional, notes: notes || null,
        });
      } else {
        await operationsApi.recordHotoTransferV2({
          device_serial: activeDevice.serial, offroll_employee_id: activeWorker.employee_id, site_code: site,
          shift_code: shift, shift_date: null, transaction_type: 'handover', physical_condition: activePhysical,
          functional_condition: activeFunctional, notes: notes || null,
          manual_override: Boolean(activeWorker.manual_override),
          manual_worker_name: activeWorker.manual_override ? activeWorker.employee_name : null,
          manual_worker_type: activeWorker.manual_override ? activeWorker.worker_type : null,
          override_reason: activeWorker.manual_override ? activeWorker.override_reason : null,
        });
      }
      if (onComplete) { try { await onComplete(); } catch { /* Transaction is committed; refresh failure is non-fatal. */ } }
      const completedFlow = flow;
      setNotice(`${completedFlow === 'handover' ? 'Handover' : 'Takeover'} recorded successfully. Ready for the next ${completedFlow}.`);
      setWorker(null); setToWorker(null); setDevice(null); setCurrentHolder(null);
      setWorkerScan(''); setDeviceScan(''); setTargetScan('');
      setPhysical('good'); setFunctional('working'); setNotes(''); setDialog(null); setSuccess(null);
      setScreen(completedFlow === 'handover' ? 'handover-worker' : 'device');
    } catch (error) { fail(error.message || 'HOTO transaction failed.'); }
    finally { setBusy(false); }
  };

  const shiftSteps = flow === 'takeover' ? ['HHD', 'GC / TL', 'Condition'] : ['GC / TL', 'HHD', 'Condition'];
  const activeStep = screen === 'handover-worker' ? 0
    : screen === 'handover-device' ? 1
    : screen === 'device' ? 0
    : screen === 'takeover-holder' ? 1
    : screen === 'condition' ? shiftSteps.length - 1 : 0;

  const stepTitle = flow === 'takeover' ? 'TAKEOVER' : 'HANDOVER';
  const recipient = flow === 'handover' ? worker : toWorker;
  const deviceSummary = device && <div className="hw-device-summary">
    <div className="hw-device-icon"><Package size={22}/></div>
    <div className="hw-device-info"><small>HHD IDENTIFIED</small><strong>{device.serial}</strong><span>IMEI: {device.imei || 'Not recorded'} · {device.make || ''} {device.model || ''}</span></div>
  </div>;

  const backButton = (screenName, label = 'Back') => <button type="button" className="hw-back" onClick={() => { setScreen(screenName); clearMessages(); }}><ArrowLeft size={16}/>{label}</button>;
  const actionButton = (label, onClick, disabled = false) => <button type="button" className="hw-primary" onClick={onClick} disabled={busy || disabled}>{busy ? <RefreshCw className="hw-spin" size={17}/> : null}{label}<ArrowRight size={17}/></button>;
  const processSwitch = <div className="hw-process-switch" aria-label="Change HOTO process">
    <button type="button" className={flow === 'handover' ? 'active' : ''} onClick={() => startFlow('handover')} disabled={busy || !shift}>HANDOVER</button>
    {canTakeover && <button type="button" className={flow === 'takeover' ? 'active' : ''} onClick={() => startFlow('takeover')} disabled={busy}>TAKEOVER</button>}
  </div>;

  return <div className="hw-shell">
    <header className="hw-header">
      <div className="hw-brand"><div className="hw-logo">H</div><div><strong>HHD CONTROL</strong><small>HANDOVER · TAKEOVER</small></div></div>
      <div className="hw-site"><Building2 size={15}/><span>{site}</span></div>
    </header>

    <main className="hw-main">
      {error && <div className="hw-alert hw-alert-error" role="alert"><AlertTriangle size={17}/><span>{error}</span><button type="button" onClick={() => setError('')} aria-label="Dismiss error">×</button></div>}
      {notice && <div className="hw-alert hw-alert-info"><BadgeCheck size={17}/><span>{notice}</span></div>}

      {screen === 'shift' && <section className="hw-entry">
        <div className="hw-eyebrow">SERVER SHIFT CONTEXT</div>
        <h1>Select active deployment shift</h1>
        <p className="hw-subtitle">Shift windows are calculated by the database clock in Asia/Kolkata. Only currently active shifts are selectable for a new HOTO.</p>
        <div className="hw-alert hw-alert-info">
          <BadgeCheck size={17}/><span>{shiftInfo?.local_time ? `Server time · ${shiftInfo.local_time} IST` : 'Fetching database time…'}</span>
        </div>
        {(shiftInfo?.active_shifts || []).length > 1 && <div className="hw-shift-grid">
          {(shiftInfo.active_shifts || []).map((row) => <button key={row.code} type="button"
            className={`hw-shift-card ${shift === row.code ? 'selected' : ''}`}
            onClick={() => { setShift(row.code); clearMessages(); }}>
            <strong>{row.code}</strong><span>SHIFT {row.code}</span><small>{row.start}–{row.end} · Active</small>
          </button>)}
        </div>}
        {(shiftInfo?.active_shifts || []).length === 1 && <div className="hw-shift-grid">
          <div className="hw-shift-card selected"><strong>{shiftInfo.active_shifts[0].code}</strong><span>SHIFT {shiftInfo.active_shifts[0].code}</span><small>{shiftInfo.active_shifts[0].start}–{shiftInfo.active_shifts[0].end} · Auto-detected</small></div>
        </div>}
        {!(shiftInfo?.active_shifts || []).length && <div className="hw-alert hw-alert-warn"><AlertTriangle size={17}/><span>No shift is active now. Refresh the page when the next shift begins. Asset Manager can still record a takeover using the previous deployment shift retained in history.</span></div>}
        <button type="button" className="hw-primary hw-primary-wide" onClick={() => { setScreen('process'); clearMessages(); }}
          disabled={busy || ((shiftInfo?.active_shifts || []).length > 1 && !shift)}>
          Continue <ArrowRight size={17}/>
        </button>
      </section>}

      {screen === 'process' && <section>
        <div className="hw-step-toolbar">{(shiftInfo?.active_shifts || []).length > 1 ? backButton('shift') : <span/>}<span className="hw-chip">{shift ? `SHIFT ${shift}` : 'PREVIOUS DEPLOYMENT SHIFT'}</span></div>
        <div className="hw-eyebrow">ASSET MANAGER HOTO</div>
        <h1>Choose HOTO process</h1>
        <p className="hw-subtitle">Selected site: {site} · {shift ? `Shift ${shift}` : 'Takeover from previous deployment'}</p>
        <div className="hw-process-grid">
          <button type="button" className="hw-process-card" onClick={() => startFlow('handover')} disabled={!shift}>
            <span className="hw-process-icon"><ArrowRight size={22}/></span><strong>Handover to GC / TL</strong><p>Scan recipient ID, verify HR master, then scan HHD. Server validates the live assignment and device status.</p><small>{shift ? 'START HANDOVER' : 'NO ACTIVE SHIFT'} <ArrowRight size={14}/></small>
          </button>
          {canTakeover && <button type="button" className="hw-process-card" onClick={() => startFlow('takeover')}>
            <span className="hw-process-icon"><Package size={22}/></span><strong>Takeover from GC / TL</strong><p>Scan returned HHD, verify its recorded holder and receive it directly into Operations.</p><small>START TAKEOVER <ArrowRight size={14}/></small>
          </button>}
        </div>
      </section>}

      {screen === 'handover-worker' && <section className="hw-flow">
        {processSwitch}
        <StepProgress steps={shiftSteps} active={activeStep}/>
        <div className="hw-step-toolbar">{backButton('process')}<span className="hw-chip">SHIFT {shift} · HANDOVER</span></div>
        <div className="hw-eyebrow">STEP 1 · IDENTIFY RECIPIENT</div>
        <h1>Scan GC / TL ID</h1>
        <p className="hw-subtitle">The ID is checked against the site HR master. A worker must not already be holding another HHD.</p>
        <div className="hw-card">
          <HotoScanField id="hoto-worker-id" label="GC / TL ID" value={workerScan} onChange={setWorkerScan} placeholder="Scan or enter GC / TL ID" onSubmit={() => validateWorker(workerScan, false)} onScan={(value) => validateWorker(value, false)} busy={busy}/>
          {actionButton('Validate GC / TL ID', () => validateWorker(workerScan, false), !text(workerScan))}
        </div>
      </section>}

      {screen === 'handover-device' && <section className="hw-flow">
        {processSwitch}
        <StepProgress steps={shiftSteps} active={activeStep}/>
        <div className="hw-step-toolbar">{backButton('handover-worker')}<span className="hw-chip">SHIFT {shift} · HANDOVER</span></div>
        <div className="hw-eyebrow">STEP 2 · IDENTIFY DEVICE</div>
        <h1>Scan HHD IMEI</h1>
        <p className="hw-subtitle">Recipient verified. Scan the HHD to check its primary custodian, stock status and current holder.</p>
        <div className="hw-card">
          <div className="hw-person-summary"><UserRound size={19}/><div><small>VALIDATED GC / TL</small><strong>{worker?.employee_name} · {worker?.employee_id}</strong><span>{worker?.worker_type} · {worker?.site_code}{worker?.manual_override ? ' · Manual override' : ' · HR master'}</span></div></div>
          <HotoScanField id="hoto-handover-imei" label="HHD IMEI / Barcode" value={deviceScan} onChange={setDeviceScan} placeholder="Scan or enter HHD IMEI" onSubmit={() => resolveDevice(deviceScan, 'handover')} onScan={(value) => resolveDevice(value, 'handover')} busy={busy}/>
          {actionButton('Validate HHD', () => resolveDevice(deviceScan, 'handover'), !text(deviceScan))}
        </div>
      </section>}

      {screen === 'device' && <section className="hw-flow">
        {processSwitch}
        <StepProgress steps={shiftSteps} active={activeStep}/>
        <div className="hw-step-toolbar">{backButton('process')}<span className="hw-chip">SHIFT {shift} · {stepTitle}</span></div>
        <div className="hw-eyebrow">STEP 1 · IDENTIFY DEVICE</div>
        <h1>{flow === 'takeover' ? 'Scan HHD IMEI' : 'Scan HHD IMEI'}</h1>
        <p className="hw-subtitle">{flow === 'takeover' ? 'The current GC / TL holder will be identified automatically. Duplicate takeovers are blocked.' : 'Scan the HHD to identify its current GC / TL holder before selecting the recipient.'}</p>
        <div className="hw-card">
          <HotoScanField id="hoto-device-imei" label="HHD IMEI / Barcode" value={deviceScan} onChange={setDeviceScan} placeholder="Scan or enter HHD IMEI" onSubmit={() => resolveDevice(deviceScan, 'takeover')} onScan={(value) => resolveDevice(value, 'takeover')} busy={busy}/>
          {actionButton('Validate HHD for takeover', () => resolveDevice(deviceScan, 'takeover'), !text(deviceScan))}
        </div>
      </section>}


      {screen === 'takeover-holder' && <section className="hw-flow">
        {processSwitch}
        <StepProgress steps={shiftSteps} active={activeStep}/>
        <div className="hw-step-toolbar">{backButton('device')}<span className="hw-chip">SHIFT {shift || 'PREVIOUS'} · TAKEOVER</span></div>
        <div className="hw-eyebrow">STEP 2 · VERIFY CURRENT HOLDER</div>
        <h1>Scan current GC / TL ID</h1>
        <p className="hw-subtitle">Verify that the person returning this HHD matches its current recorded holder.</p>
        <div className="hw-card">
          <div className="hw-current-holder"><small>RECORDED HHD HOLDER</small><strong>{currentHolder?.employee_name || currentHolder?.employee_id || 'Current holder'}</strong><span>{currentHolder?.employee_id || '—'}</span></div>
          <HotoScanField id="hoto-takeover-holder-id" label="GC / TL Employee ID or Valinor ID" value={targetScan} onChange={setTargetScan} placeholder="Scan Employee ID or Valinor ID" onSubmit={() => validateTakeoverHolder(targetScan)} onScan={(value) => validateTakeoverHolder(value)} busy={busy}/>
          {actionButton('Verify holder ID', () => validateTakeoverHolder(targetScan), !text(targetScan))}
        </div>
      </section>}

      {screen === 'condition' && <section className="hw-flow">
        {processSwitch}
        <StepProgress steps={shiftSteps} active={activeStep}/>
        <div className="hw-step-toolbar">{backButton(flow === 'handover' ? 'handover-device' : 'device')}<span className="hw-chip">SHIFT {shift} · {stepTitle}</span></div>
        <div className="hw-eyebrow">FINAL STEP · DEVICE CONDITION</div>
        <h1>{flow === 'handover' ? 'Confirm handover condition' : 'Confirm takeover condition'}</h1>
        <p className="hw-subtitle">Record the physical and functional condition before completing the transaction.</p>
        <div className="hw-card">
          {flow === 'handover' && <div className="hw-person-summary"><UserRound size={19}/><div><small>RECEIVING GC / TL</small><strong>{worker?.employee_name} · {worker?.employee_id}</strong><span>{worker?.worker_type}{worker?.manual_override ? ' · Manual override' : ' · HR master validated'}</span></div></div>}
          {flow === 'takeover' && <div className="hw-current-holder"><small>RETURNED BY GC / TL</small><strong>{currentHolder?.employee_name || currentHolder?.employee_id || 'Current holder'}</strong><span>{currentHolder?.employee_id || '—'} · Destination: Operations Inventory</span></div>}
          {deviceSummary}
          <ConditionPicker physical={physical} functional={functional} onPhysical={setPhysical} onFunctional={setFunctional} notes={notes} onNotes={setNotes}/>
          {flow === 'handover' && (physical !== 'good' || functional !== 'working') && <div className="hw-alert hw-alert-error"><ShieldAlert size={17}/><span>Damaged or non-working HHDs cannot be deployed. Use the Custodian damage-report action to move them into Operations Damage Inventory.</span></div>}
          {flow === 'takeover' && (physical !== 'good' || functional !== 'working') && <div className="hw-alert hw-alert-warn"><AlertTriangle size={17}/><span>This HHD will be received into Operations quarantine, not available stock.</span></div>}
          <div className="hw-confirm-meta"><span>{flow === 'takeover' ? `Previous deployment shift: ${device?.deployment_shift_code || 'retained from history'}` : `Deployment shift: ${shift}`}</span><span>Date and time: captured by server at confirmation</span></div>
          {actionButton(`Confirm ${flow}`, submitTransaction, flow === 'handover' && (physical !== 'good' || functional !== 'working'))}
        </div>
      </section>}

      {screen === 'success' && <section className="hw-success">
        <div className="hw-success-icon"><CheckCircle2 size={31}/></div>
        <div className="hw-eyebrow">TRANSACTION RECORDED</div>
        <h1>{flow === 'handover' ? 'Handover completed' : 'Takeover completed'}</h1>
        <p>{flow === 'handover' ? `Verified HHD deployed to ${worker?.employee_name}.` : 'HHD received directly into Operations inventory. Custodian verification is required before redeployment.'}</p>
        <div className="hw-success-card">
          <SummaryRow label="Reference" value={success?.hoto_id || 'Recorded'}/>
          <SummaryRow label="Deployment shift" value={flow === 'takeover' ? success?.previous_deployment_shift_code || success?.shift_code || 'Preserved from previous HOTO' : success?.shift_code || shift}/>
          <SummaryRow label="Process" value={pretty(flow)}/>
          <SummaryRow label="HHD Serial" value={success?.serial || device?.serial}/>
          <SummaryRow label="IMEI" value={device?.imei}/>
          <SummaryRow label="GC / TL" value={flow === 'takeover' ? currentHolder?.employee_name || currentHolder?.employee_id : worker?.employee_name}/>
          <SummaryRow label="Condition" value={`${pretty(physical)} · ${pretty(functional)}`}/>
          <SummaryRow label="Date & time" value={success?.timestamp}/>
          <SummaryRow label="Validation" value={worker?.manual_override ? 'Manual override recorded' : 'HR master validated'}/>
          {flow === 'takeover' && <SummaryRow label="Operations stock result" value={physical === 'good' && functional === 'working' ? 'Available' : 'Quarantined'}/>}
        </div>
        <button type="button" className="hw-primary hw-primary-wide" onClick={resetTransaction}>Start another HOTO <ArrowRight size={17}/></button>
      </section>}
    </main>

    {dialog && <div className="hw-modal-backdrop" role="presentation">
      <section className="hw-modal" role="dialog" aria-modal="true" aria-labelledby="hw-dialog-title">
        <div className="hw-modal-icon">{dialog.type.startsWith('override') ? <ShieldAlert size={22}/> : <AlertTriangle size={22}/>}</div>
        <h2 id="hw-dialog-title">{dialog.title}</h2>
        <p>{dialog.message}</p>
        {dialog.type.startsWith('override') && <>
          <div className="hw-override-fields">
            <label>GC / TL ID<input value={overrideForm.employee_id} onChange={(event) => setOverrideForm((current) => ({ ...current, employee_id: event.target.value.toUpperCase() }))} placeholder="Enter ID"/></label>
            <label>GC / TL full name<input value={overrideForm.employee_name} onChange={(event) => setOverrideForm((current) => ({ ...current, employee_name: event.target.value }))} placeholder="Enter full name"/></label>
            <label>Worker type<select value={overrideForm.worker_type} onChange={(event) => setOverrideForm((current) => ({ ...current, worker_type: event.target.value }))}><option value="GC">GC</option><option value="TL">TL</option></select></label>
            <label>Override reason<textarea value={overrideForm.reason} onChange={(event) => setOverrideForm((current) => ({ ...current, reason: event.target.value }))} rows={2} placeholder="Why is HR master validation being overridden?"/></label>
          </div>
          <div className="hw-alert hw-alert-warn"><AlertTriangle size={16}/><span>Manual override will be recorded with operator, date/time and reason in the audit trail. This does not update the HR master.</span></div>
          <div className="hw-modal-actions">
            <button type="button" className="hw-secondary" onClick={() => setDialog(null)}>Cancel</button>
            <button type="button" className="hw-primary" onClick={acceptManualOverride}>Validate override <ArrowRight size={16}/></button>
          </div>
        </>}
      </section>
    </div>}
  </div>;
}
