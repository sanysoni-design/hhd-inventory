import { useEffect, useMemo, useState } from 'react';
import {
  Activity, AlertTriangle, ArrowLeftRight, Boxes, CheckCircle2, Clock3, History,
  Monitor, Package, RefreshCw, ScanLine, Settings2, ShieldCheck, Smartphone,
  Truck, Wrench, XCircle
} from 'lucide-react';

const STORAGE_KEY = 'hhd_shift_custody_preview_v1';
const SITES = ['ONE NCR DC', 'TAURU DC', 'BANGALORE DC'];
const DEFAULT_SHIFTS = [
  { code: 'A', start: '08:00', end: '17:00' },
  { code: 'B', start: '14:00', end: '23:00' },
  { code: 'C', start: '23:00', end: '08:00' },
];
const todayIndia = () => new Intl.DateTimeFormat('en-CA', {
  timeZone: 'Asia/Kolkata', year: 'numeric', month: '2-digit', day: '2-digit',
}).format(new Date());
const indiaClock = () => new Intl.DateTimeFormat('en-GB', {
  timeZone: 'Asia/Kolkata', hour: '2-digit', minute: '2-digit', second: '2-digit', hour12: false,
}).format(new Date());
const nowLocalIndia = () => `${todayIndia()}T${indiaClock().slice(0,5)}`;
const id = () => `EVT-${Math.random().toString(36).slice(2,9).toUpperCase()}`;
const mins = (value) => Number(value.slice(0,2))*60 + Number(value.slice(3,5));
const human = (value) => String(value || '').replaceAll('_',' ').replace(/\\b\\w/g, c=>c.toUpperCase());
const seed = () => {
  const date = todayIndia();
  const timestamp = `${date}T${indiaClock()}`;
  return {
    schedules: Object.fromEntries(SITES.map(site => [site, [{
      version: 1, effectiveFrom: '2000-01-01T00:00', createdAt: timestamp, createdBy: 'Preview Admin',
      shifts: DEFAULT_SHIFTS.map(x=>({...x}))
    }]])),
    devices: [
      { serial:'HHD-OPS-001', imei:'865420000000001', site:SITES[0], status:'ops_pending', owner:'operations', condition:'good_working', source:'Asset Manager takeover', previousShift:'A', previousBusinessDate:date, holder:'', cycle:2 },
      { serial:'HHD-OPS-002', imei:'865420000000002', site:SITES[0], status:'ops_pending', owner:'operations', condition:'good_working', source:'STO receipt', previousShift:'', previousBusinessDate:'', holder:'', cycle:1 },
      { serial:'HHD-OPS-003', imei:'865420000000003', site:SITES[0], status:'verified_ready', owner:'operations', condition:'good_working', source:'STO receipt', previousShift:'', previousBusinessDate:'', verificationShift:'B', verifiedBy:'CUST-001', verifiedAt:timestamp, holder:'', cycle:1 },
      { serial:'HHD-OPS-004', imei:'865420000000004', site:SITES[0], status:'with_gc', owner:'operations', condition:'good_working', source:'HOTO', previousShift:'', previousBusinessDate:'', deployedShift:'A', deploymentDate:date, holder:'GC-EMP-014', cycle:1 },
      { serial:'HHD-OPS-005', imei:'865420000000005', site:SITES[0], status:'with_gc', owner:'operations', condition:'good_working', source:'HOTO', previousShift:'', previousBusinessDate:'', deployedShift:'B', deploymentDate:date, holder:'GC-EMP-021', cycle:1 },
      { serial:'HHD-OPS-006', imei:'865420000000006', site:SITES[0], status:'damage_inventory', owner:'operations', condition:'damaged_not_working', source:'Damage report', previousShift:'C', previousBusinessDate:date, damageShift:'C', holder:'', damageNote:'Scanner lens cracked', cycle:1 },
      { serial:'HHD-OPS-007', imei:'865420000000007', site:SITES[0], status:'with_gc', owner:'operations', condition:'good_working', source:'HOTO', previousShift:'', previousBusinessDate:'', deployedShift:'C', deploymentDate:date, holder:'TL-EMP-033', cycle:1 },
      { serial:'HHD-OPS-008', imei:'865420000000008', site:SITES[1], status:'ops_pending', owner:'operations', condition:'good_working', source:'STO receipt', previousShift:'', previousBusinessDate:'', holder:'', cycle:1 },
      { serial:'HHD-OPS-009', imei:'865420000000009', site:SITES[2], status:'verified_ready', owner:'operations', condition:'good_working', source:'Site IT repair return', previousShift:'C', previousBusinessDate:date, verificationShift:'A', verifiedBy:'CUST-009', verifiedAt:timestamp, holder:'', cycle:3 },
    ],
    activity: [
      { id:id(),time:timestamp,site:SITES[0],serial:'HHD-OPS-004',action:'HOTO handover',actor:'ASSET-MGR-01',details:'Shift A → GC-EMP-014' },
      { id:id(),time:timestamp,site:SITES[0],serial:'HHD-OPS-001',action:'Asset Manager takeover',actor:'ASSET-MGR-01',details:'Returned from GC/TL; previous deployment Shift A retained' },
      { id:id(),time:timestamp,site:SITES[0],serial:'HHD-OPS-003',action:'Physical verification',actor:'CUST-001',details:'Verified and marked Ready to Deploy' },
    ],
    sessions: [],
  };
};
const loadState = () => {
  try {
    const raw = localStorage.getItem(STORAGE_KEY);
    return raw ? JSON.parse(raw) : seed();
  } catch { return seed(); }
};
const isInWindow = (time,start,end) => {
  const t=mins(time),a=mins(start),b=mins(end);
  return a<b ? t>=a && t<b : t>=a || t<b;
};
const businessDateFor = (date,time,shift) => {
  const current=mins(time),start=mins(shift.start),end=mins(shift.end);
  if(start>end && current<end) {
    const d=new Date(date+'T00:00:00Z'); d.setUTCDate(d.getUTCDate()-1); return d.toISOString().slice(0,10);
  }
  return date;
};
function Badge({children,tone='neutral'}) {
  const colors={success:'bg-emerald-50 text-emerald-700 ring-emerald-200',warning:'bg-amber-50 text-amber-800 ring-amber-200',danger:'bg-rose-50 text-rose-700 ring-rose-200',info:'bg-sky-50 text-sky-700 ring-sky-200',neutral:'bg-slate-100 text-slate-700 ring-slate-200',purple:'bg-violet-50 text-violet-700 ring-violet-200'};
  return <span className={`inline-flex rounded-full px-2.5 py-1 text-xs font-semibold ring-1 ring-inset ${colors[tone]||colors.neutral}`}>{children}</span>;
}
function Card({children,className=''}) { return <section className={`rounded-2xl border border-slate-200 bg-white p-4 shadow-sm ${className}`}>{children}</section>; }
function Field({label,hint,children}) { return <label className="grid gap-1.5 text-sm font-medium text-slate-700"><span>{label}</span>{children}{hint&&<small className="font-normal text-slate-500">{hint}</small>}</label>; }
const inputCls='w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm outline-none focus:border-emerald-600 focus:ring-2 focus:ring-emerald-100';
const buttonPrimary='inline-flex items-center justify-center gap-2 rounded-lg bg-emerald-700 px-4 py-2.5 text-sm font-semibold text-white hover:bg-emerald-800 disabled:cursor-not-allowed disabled:opacity-40';
const buttonSecondary='inline-flex items-center justify-center gap-2 rounded-lg border border-slate-300 bg-white px-4 py-2.5 text-sm font-semibold text-slate-700 hover:bg-slate-50 disabled:opacity-40';
const statusInfo = (d) => ({
  ops_pending:['Verification pending','warning'],
  verified_ready:['Verified · Ready to deploy','success'],
  with_gc:['With GC / TL','info'],
  damage_inventory:['Operations Damage Inventory','danger'],
  in_transit_site_it:['In transit to Site IT','purple'],
}[d.status] || [human(d.status),'neutral']);

export default function ShiftCustodyPreview() {
  const [data,setData] = useState(loadState);
  const [site,setSite] = useState(SITES[0]);
  const [role,setRole] = useState('custodian');
  const [tab,setTab] = useState('dashboard');
  const [demoDate,setDemoDate] = useState(todayIndia());
  const [demoTime,setDemoTime] = useState('15:00');
  const [selectedShift,setSelectedShift] = useState('');
  const [serial,setSerial] = useState('HHD-OPS-001');
  const [gc,setGc] = useState('GC-EMP-014');
  const [newGc,setNewGc] = useState('GC-EMP-032');
  const [damageNote,setDamageNote] = useState('Physical damage noticed during check');
  const [condition,setCondition] = useState('damaged_not_working');
  const [notice,setNotice] = useState('Demo data is stored only in this browser. No production API or database is used.');
  const [error,setError] = useState('');
  const [newShift,setNewShift] = useState({A:{start:'08:00',end:'17:00'},B:{start:'14:00',end:'23:00'},C:{start:'23:00',end:'08:00'}});
  const [effectiveFrom,setEffectiveFrom] = useState(nowLocalIndia());

  useEffect(()=>{ try{localStorage.setItem(STORAGE_KEY,JSON.stringify(data));}catch{} },[data]);
  const scheduleVersions=data.schedules[site]||[];
  const schedule=[...scheduleVersions].filter(v=>v.effectiveFrom<=`${demoDate}T${demoTime}`).sort((a,b)=>b.effectiveFrom.localeCompare(a.effectiveFrom))[0]||scheduleVersions[0];
  const shifts=schedule?.shifts||DEFAULT_SHIFTS;
  const activeShifts=shifts.filter(s=>isInWindow(demoTime,s.start,s.end));
  const effectiveShift=activeShifts.length===1?activeShifts[0].code:(activeShifts.some(s=>s.code===selectedShift)?selectedShift:'');
  const siteDevices=data.devices.filter(d=>d.site===site);
  const device=siteDevices.find(d=>d.serial===serial||d.imei===serial);
  const shiftCounts=shifts.map(s=>({
    ...s,
    withGc:siteDevices.filter(d=>d.status==='with_gc'&&d.deployedShift===s.code).length,
    returned:siteDevices.filter(d=>d.status==='ops_pending'&&d.previousShift===s.code).length,
    ready:siteDevices.filter(d=>d.status==='verified_ready'&&d.verificationShift===s.code).length,
  }));
  const addActivity=(serialValue,action,details) => ({id:id(),time:`${demoDate}T${demoTime}:00+05:30`,site,serial:serialValue,action,actor:role==='admin'?'PREVIEW-ADMIN':role==='asset_manager'?'ASSET-MGR-01':'CUST-001',details});
  const transact=(fn) => {setError('');setNotice('');try{fn();}catch(e){setError(e.message);}};
  const requireShift=() => {
    if(!activeShifts.length) throw new Error('No configured shift is active at the selected Kolkata time.');
    if(!effectiveShift) throw new Error('Select one of the active overlapping shifts before continuing.');
    return shifts.find(s=>s.code===effectiveShift);
  };
  const updateDevice=(serialValue,patch,activity) => {
    setData(prev=>({...prev,devices:prev.devices.map(d=>d.serial===serialValue?{...d,...patch}:d),activity:[activity,...prev.activity]}));
  };
  const verify=() => transact(()=>{
    if(role!=='custodian') throw new Error('Only a Custodian can perform physical verification.');
    requireShift();
    const d=device;if(!d)throw new Error('HHD barcode was not found at this site.');
    if(d.status==='verified_ready') {setNotice(`${d.serial} is already verified and Ready to Deploy. No duplicate verification was created.`);return;}
    if(d.status!=='ops_pending') throw new Error(`${d.serial} is currently ${statusInfo(d)[0]}. It cannot be verified from this state.`);
    if(d.condition!=='good_working')throw new Error('Damaged or non-working HHD cannot be marked Ready to Deploy. Move it to Operations Damage Inventory.');
    const shift=effectiveShift;
    const activity=addActivity(d.serial,'Physical verification',`Verified for context Shift ${shift}. Previous deployment: ${d.previousShift||'Not applicable'}.`);
    updateDevice(d.serial,{status:'verified_ready',verificationShift:shift,verifiedBy:'CUST-001',verifiedAt:`${demoDate}T${demoTime}:00+05:30`},activity);
    setNotice(`${d.serial} physically verified. It is Ready to Deploy; no Custodian assignment or HOTO was created.`);
  });
  const handover=() => transact(()=>{
    if(role!=='asset_manager')throw new Error('Only Asset Manager or Admin can deploy an HHD.');
    const shift=requireShift();const d=device;
    if(!d)throw new Error('HHD barcode was not found.');
    if(d.status!=='verified_ready')throw new Error('Custodian physical verification is required before HOTO.');
    if(d.condition!=='good_working')throw new Error('Damaged or non-working HHD cannot be deployed.');
    if(!gc.trim())throw new Error('Enter the receiving GC/TL employee ID.');
    if(siteDevices.some(x=>x.status==='with_gc'&&x.holder.toUpperCase()===gc.trim().toUpperCase()))throw new Error('This GC/TL is already holding another active HHD.');
    const activity=addActivity(d.serial,'Asset Manager HOTO',`Operations → ${gc.trim().toUpperCase()} · Shift ${shift.code}`);
    updateDevice(d.serial,{status:'with_gc',holder:gc.trim().toUpperCase(),deployedShift:shift.code,deploymentDate:businessDateFor(demoDate,demoTime,shift),previousShift:d.previousShift||d.deployedShift||'',verificationShift:d.verificationShift},activity);
    setNotice(`${d.serial} handed over to ${gc.trim().toUpperCase()} under Shift ${shift.code}.`);
  });
  const takeover=() => transact(()=>{
    if(role!=='asset_manager')throw new Error('Only Asset Manager or Admin can take over an HHD from GC/TL.');
    const d=device;if(!d||d.status!=='with_gc')throw new Error('Takeover requires a device currently held by a GC/TL.');
    if(!activeShifts.length)throw new Error('No active shift window is configured.');
    const previous=d.deployedShift;
    const activity=addActivity(d.serial,'Asset Manager takeover',`Returned from ${d.holder} · Original deployment Shift ${previous} retained · Takeover time ${demoTime} Kolkata`);
    updateDevice(d.serial,{status:'ops_pending',holder:'',previousShift:previous,previousBusinessDate:d.deploymentDate||demoDate,deployedShift:'',verificationShift:'',verifiedBy:'',verifiedAt:'',source:'Asset Manager takeover',cycle:d.cycle+1,condition:'good_working'},activity);
    setNotice(`${d.serial} returned to Operations. Original Shift ${previous} is retained in history. Custodian verification is required before redeployment.`);
  });
  const swap=() => transact(()=>{
    if(role!=='custodian')throw new Error('Mid-shift swap is restricted to Custodians.');
    const d=device;if(!d||d.status!=='with_gc')throw new Error('Mid-shift swap requires an HHD currently with a GC/TL.');
    if(!activeShifts.some(s=>s.code===d.deployedShift))throw new Error(`This HHD belongs to Shift ${d.deployedShift}; that shift is not active now.`);
    if(activeShifts.length>1 && effectiveShift!==d.deployedShift)throw new Error(`This HHD belongs to Shift ${d.deployedShift}. Select that shift for the swap.`);
    if(!newGc.trim())throw new Error('Enter incoming GC/TL ID.');
    if(d.holder.toUpperCase()===newGc.trim().toUpperCase())throw new Error('Incoming GC/TL is already the current holder.');
    if(siteDevices.some(x=>x.status==='with_gc'&&x.serial!==d.serial&&x.holder.toUpperCase()===newGc.trim().toUpperCase()))throw new Error('Incoming GC/TL is already holding another active HHD.');
    const activity=addActivity(d.serial,'Custodian mid-shift swap',`${d.holder} → ${newGc.trim().toUpperCase()} · Shift ${d.deployedShift} retained`);
    updateDevice(d.serial,{holder:newGc.trim().toUpperCase()},activity);
    setNotice(`${d.serial} swapped to ${newGc.trim().toUpperCase()}. Deployment shift ${d.deployedShift} was preserved.`);
  });
  const reportDamage=() => transact(()=>{
    if(role!=='custodian')throw new Error('Only Custodians can report and move devices into Operations Damage Inventory.');
    const d=device;if(!d)throw new Error('HHD barcode was not found at this site.');
    if(!['ops_pending','verified_ready','with_gc'].includes(d.status))throw new Error('This HHD is already in damage or transit status.');
    if(!damageNote.trim())throw new Error('Damage remarks are required.');
    const prior=d.status,priorHolder=d.holder||'Operations Inventory',priorShift=d.deployedShift||d.previousShift||'';
    const activity=addActivity(d.serial,'Moved to Operations Damage Inventory',`From ${human(prior)} · Holder ${priorHolder} · Shift ${priorShift||'—'} · ${damageNote}`);
    updateDevice(d.serial,{status:'damage_inventory',owner:'operations',condition,holder:'',damageNote,damagePreviousStatus:prior,damagePreviousHolder:priorHolder,damageShift:priorShift,source:'Damage report'},activity);
    setNotice(`${d.serial} moved into Operations Damage Inventory. Any active GC/TL deployment has been closed in this preview.`);
  });
  const sendDamageToIt=() => transact(()=>{
    if(role!=='asset_manager'&&role!=='admin')throw new Error('Only Asset Manager or Admin can initiate a repair STO to Site IT.');
    const d=device;if(!d||d.status!=='damage_inventory')throw new Error('Select an HHD in Operations Damage Inventory.');
    const activity=addActivity(d.serial,'STO dispatched to Site IT',`Damage repair transfer · ${site} → Site IT`);
    updateDevice(d.serial,{status:'in_transit_site_it',owner:'in_transit',source:'Damage repair STO'},activity);
    setNotice(`${d.serial} dispatched to Site IT under a demo damage-repair STO.`);
  });
  const returnFromIt=() => transact(()=>{
    if(role!=='site_it')throw new Error('Select Site IT role to receive a repaired HHD into Operations.');
    const d=device;if(!d||d.status!=='in_transit_site_it')throw new Error('Select a device currently in transit to Site IT.');
    const activity=addActivity(d.serial,'Site IT repair return to Operations',`Device received after repair · New verification cycle ${d.cycle+1}`);
    updateDevice(d.serial,{status:'ops_pending',owner:'operations',condition:'good_working',holder:'',source:'Site IT repair return',previousShift:d.damageShift||d.previousShift||'',deployedShift:'',verificationShift:'',verifiedBy:'',verifiedAt:'',cycle:d.cycle+1,damageNote:''},activity);
    setNotice(`${d.serial} returned from Site IT to Operations. Fresh Custodian verification is required.`);
  });
  const saveSchedule=() => transact(()=>{
    if(role!=='admin')throw new Error('Only Admin can manage site shift timings.');
    if(!effectiveFrom)throw new Error('Effective-from date and time are required.');
    for(const s of Object.values(newShift))if(!s.start||!s.end||s.start===s.end)throw new Error('Every shift needs valid, different start and end times.');
    const versions=data.schedules[site]||[];
    if(versions.some(v=>v.effectiveFrom===effectiveFrom))throw new Error('A schedule version already exists at this effective time.');
    const version=Math.max(0,...versions.map(v=>v.version))+1;
    const next={version,effectiveFrom,createdAt:`${demoDate}T${demoTime}:00+05:30`,createdBy:'PREVIEW-ADMIN',shifts:['A','B','C'].map(code=>({code,...newShift[code]}))};
    setData(prev=>({...prev,schedules:{...prev.schedules,[site]:[...versions,next].sort((a,b)=>a.effectiveFrom.localeCompare(b.effectiveFrom))},activity:[addActivity('—','Shift schedule updated',`Version ${version} effective ${effectiveFrom}`),...prev.activity]}));
    setSelectedShift('');
    setNotice(`Schedule version ${version} saved in this browser for ${site}. Existing transactions remain unchanged.`);
  });
  const reset=()=>{if(!window.confirm('Reset all demo data stored in this browser?'))return;setData(seed());setSelectedShift('');setSerial('HHD-OPS-001');setNotice('Demo data reset.');setError('');};

  const tabs=[
    ['dashboard','Dashboard',Activity,'all'],
    ['custody','Physical Verification',ScanLine,'custodian'],
    ['hoto','Asset Manager HOTO',Package,'asset_manager'],
    ['swap','Mid-shift Swap',ArrowLeftRight,'custodian'],
    ['damage','Damage Inventory',Wrench,'all'],
    ['admin','Shift Management',Settings2,'admin'],
    ['history','Audit Trail',History,'all'],
  ];
  const visibleTabs=tabs.filter(t=>t[3]==='all'||t[3]===role);
  const selectedSchedule=shifts.find(s=>s.code===effectiveShift);
  const counts={
    withGc:siteDevices.filter(d=>d.status==='with_gc').length,
    opsPending:siteDevices.filter(d=>d.status==='ops_pending').length,
    ready:siteDevices.filter(d=>d.status==='verified_ready').length,
    damaged:siteDevices.filter(d=>d.status==='damage_inventory').length,
    transit:siteDevices.filter(d=>d.status==='in_transit_site_it').length,
  };
  const chooseSerial=(value)=>{setSerial(value);setError('');setNotice('');};

  return <div className="min-h-screen bg-slate-50 text-slate-900">
    <header className="sticky top-0 z-30 border-b border-slate-200 bg-white/95 backdrop-blur">
      <div className="mx-auto flex max-w-7xl flex-wrap items-center justify-between gap-3 px-4 py-3">
        <div className="flex items-center gap-3"><div className="flex h-10 w-10 items-center justify-center rounded-xl bg-emerald-800 text-lg font-black text-white">H</div><div><div className="font-bold tracking-tight">HHD Control <span className="text-emerald-700">/ Shift preview</span></div><div className="text-xs text-slate-500">Isolated browser demo · no production connection</div></div></div>
        <div className="flex flex-wrap items-center gap-2">
          <Badge tone="warning">Preview only</Badge>
          <span className="rounded-lg bg-slate-100 px-3 py-2 text-xs font-semibold text-slate-700">Live Kolkata time: {indiaClock()}</span>
        </div>
      </div>
    </header>
    <main className="mx-auto grid max-w-7xl gap-5 px-4 py-5 lg:grid-cols-[230px_minmax(0,1fr)]">
      <aside className="space-y-4">
        <Card>
          <div className="mb-3 text-xs font-bold uppercase tracking-wider text-slate-500">Preview controls</div>
          <Field label="Test role">
            <select className={inputCls} value={role} onChange={e=>{setRole(e.target.value);setError('');setNotice(`Preview role: ${human(e.target.value)}`);}}>
              <option value="custodian">Custodian</option><option value="asset_manager">Asset Manager</option><option value="admin">Admin</option><option value="site_it">Site IT</option>
            </select>
          </Field>
          <div className="mt-3"><Field label="Site">
            <select className={inputCls} value={site} onChange={e=>{setSite(e.target.value);setSelectedShift('');setSerial('');setError('');setNotice('Site changed.');}}>
              {SITES.map(s=><option key={s}>{s}</option>)}
            </select>
          </Field></div>
          <div className="mt-3"><Field label="Test date (Kolkata)">
            <input className={inputCls} type="date" value={demoDate} onChange={e=>{setDemoDate(e.target.value);setSelectedShift('');}}/>
          </Field></div>
          <div className="mt-3"><Field label="Simulated transaction time" hint="This clock only simulates the database time for preview tests.">
            <input className={inputCls} type="time" value={demoTime} onChange={e=>{setDemoTime(e.target.value);setSelectedShift('');}}/>
          </Field></div>
          <div className="mt-2 flex flex-wrap gap-1.5">
            {['11:00','15:00','18:00','00:30'].map(t=><button key={t} onClick={()=>{setDemoTime(t);setSelectedShift('');}} className={`rounded-md px-2 py-1 text-xs font-semibold ${demoTime===t?'bg-emerald-800 text-white':'bg-slate-100 text-slate-700'}`}>{t}</button>)}
          </div>
        </Card>
        <nav className="grid gap-1 rounded-2xl border border-slate-200 bg-white p-2 shadow-sm">
          {visibleTabs.map(([key,label,Icon])=><button key={key} onClick={()=>{setTab(key);setError('');setNotice('');}} className={`flex items-center gap-3 rounded-xl px-3 py-2.5 text-left text-sm font-semibold ${tab===key?'bg-emerald-50 text-emerald-800':'text-slate-600 hover:bg-slate-50'}`}><Icon size={17}/>{label}</button>)}
        </nav>
        <button onClick={reset} className="w-full rounded-xl border border-rose-200 bg-white px-3 py-2 text-sm font-semibold text-rose-700 hover:bg-rose-50">Reset demo data</button>
      </aside>
      <section className="min-w-0 space-y-4">
        <div className="flex flex-wrap items-start justify-between gap-2">
          <div><div className="text-xs font-bold uppercase tracking-widest text-emerald-700">Operations lifecycle</div><h1 className="mt-1 text-2xl font-bold tracking-tight">{tabs.find(t=>t[0]===tab)?.[1]}</h1><p className="mt-1 text-sm text-slate-500">{site} · Asia/Kolkata · Schedule v{schedule?.version||'—'}</p></div>
          <div className="flex flex-wrap items-center gap-2">
            {activeShifts.length===1?<Badge tone="success">Auto shift {activeShifts[0].code}</Badge>:activeShifts.length>1?<Badge tone="warning">Overlap · {activeShifts.map(s=>s.code).join(' + ')}</Badge>:<Badge tone="danger">No active shift</Badge>}
          </div>
        </div>
        {activeShifts.length>1&&<Card className="border-amber-300 bg-amber-50">
          <div className="font-semibold text-amber-900">Overlapping shifts: select the shift for this transaction</div>
          <div className="mt-2 flex flex-wrap gap-2">{activeShifts.map(s=><button key={s.code} onClick={()=>setSelectedShift(s.code)} className={`rounded-lg border px-4 py-2 text-sm font-semibold ${effectiveShift===s.code?'border-emerald-700 bg-emerald-700 text-white':'border-slate-300 bg-white text-slate-700'}`}>Shift {s.code} · {s.start}–{s.end}</button>)}</div>
          <p className="mt-2 text-xs text-amber-800">A previous deployment shift is retained separately. Custodian verification does not choose the next deployment shift; Asset Manager selects it at HOTO.</p>
        </Card>}
        {error&&<div role="alert" className="flex items-start gap-2 rounded-xl border border-rose-200 bg-rose-50 p-3 text-sm text-rose-800"><AlertTriangle size={17}/>{error}<button className="ml-auto" onClick={()=>setError('')}><X size={15}/></button></div>}
        {notice&&<div role="status" className="rounded-xl border border-emerald-200 bg-emerald-50 p-3 text-sm text-emerald-900">{notice}</div>}

        {tab==='dashboard'&&<>
          <div className="grid gap-3 sm:grid-cols-2 xl:grid-cols-5">
            {[
              ['With GC / TL',counts.withGc,Smartphone,'info'],
              ['Verification pending',counts.opsPending,Clock3,'warning'],
              ['Verified · Ready',counts.ready,CheckCircle2,'success'],
              ['Damage inventory',counts.damaged,Wrench,'danger'],
              ['In transit to Site IT',counts.transit,Truck,'purple'],
            ].map(([label,value,Icon,tone])=><Card key={label}><div className="flex items-center justify-between text-sm text-slate-500">{label}<Icon size={18}/></div><div className="mt-2 text-3xl font-bold">{value}</div><div className="mt-1 text-xs text-slate-400">Sample {site} devices</div></Card>)}
          </div>
          <Card>
            <div className="mb-3 flex items-center justify-between gap-2"><div><h2 className="font-bold">Shift-wise HHD status</h2><p className="text-xs text-slate-500">Timings and current deployment ownership by shift</p></div><Badge tone="info">Site view</Badge></div>
            <div className="overflow-x-auto"><table className="w-full min-w-[650px] text-sm"><thead><tr className="border-b text-left text-xs uppercase text-slate-500"><th className="p-2">Shift / timing</th><th className="p-2">With GC/TL</th><th className="p-2">Returned · verify</th><th className="p-2">Ready</th><th className="p-2">Damage</th></tr></thead><tbody>
              {shiftCounts.map(s=><tr key={s.code} className="border-b last:border-0"><td className="p-3"><div className="font-semibold">Shift {s.code}</div><div className="text-xs text-slate-500">{s.start}–{s.end}</div></td><td className="p-3 font-semibold">{s.withGc}</td><td className="p-3">{s.returned}</td><td className="p-3">{s.ready}</td><td className="p-3">{siteDevices.filter(d=>d.status==='damage_inventory'&&d.damageShift===s.code).length}</td></tr>)}
            </tbody></table></div>
            <div className="mt-3 grid gap-2 text-xs text-slate-500 sm:grid-cols-3"><div>New STO / repair receipts pending verification: <b>{siteDevices.filter(d=>d.status==='ops_pending'&&!d.previousShift).length}</b></div><div>Available ready pool (shift-neutral): <b>{counts.ready}</b></div><div>Previous deployment shift retained after return: <b>{siteDevices.filter(d=>d.status==='ops_pending'&&d.previousShift).length}</b></div></div>
          </Card>
          <Card><h2 className="mb-3 font-bold">Current HHD register</h2><DeviceTable rows={siteDevices}/></Card>
        </>}
        {tab==='custody'&&<div className="grid gap-4 xl:grid-cols-2">
          <Card><div className="mb-3 flex items-center gap-2"><ScanLine className="text-emerald-700"/><h2 className="font-bold">Custodian physical verification</h2></div>
            <p className="mb-4 text-sm text-slate-600">Scan the HHD physically present in Operations. This records verification only; no Custodian device assignment or HOTO is created.</p>
            <Field label="HHD Serial / IMEI"><input list="hhd-options" className={inputCls} value={serial} onChange={e=>chooseSerial(e.target.value.toUpperCase())} placeholder="Scan barcode or enter IMEI"/><datalist id="hhd-options">{siteDevices.map(d=><option key={d.serial} value={d.serial}>{d.imei}</option>)}</datalist></Field>
            <div className="mt-3 rounded-xl bg-slate-50 p-3 text-sm">
              {device?<><div className="font-semibold">{device.serial}</div><div className="mt-1 text-xs text-slate-500">Source: {device.source} · Previous deployment: {device.previousShift||'Not applicable'}</div><div className="mt-2"><Badge tone={statusInfo(device)[1]}>{statusInfo(device)[0]}</Badge></div></>:<span className="text-slate-500">Select a sample device from this site.</span>}
            </div>
            <button className={`mt-3 ${buttonPrimary}`} onClick={verify} disabled={!effectiveShift}><ScanLine size={16}/> Verify physical receipt</button>
            <p className="mt-3 text-xs text-slate-500">If already verified and still in Operations, repeat scans show Ready to Deploy without creating duplicates.</p>
          </Card>
          <Card><h2 className="mb-3 font-bold">Verification rules</h2><ul className="space-y-2 text-sm text-slate-600"><li>• Only Operations-owned, physically received HHDs can be verified.</li><li>• A Shift A return retains Shift A as its previous deployment, even when takeover occurs during A/B overlap.</li><li>• Verification does not lock the next deployment shift.</li><li>• Asset Manager selects any currently active shift when performing the new HOTO.</li><li>• Damaged devices must be reported into Damage Inventory, not marked ready.</li></ul></Card>
        </div>}
        {tab==='hoto'&&<div className="grid gap-4 xl:grid-cols-2">
          <Card><div className="mb-3 flex items-center gap-2"><Package className="text-emerald-700"/><h2 className="font-bold">Asset Manager deployment HOTO</h2></div>
            <p className="mb-4 text-sm text-slate-600">Only Asset Manager can deploy a verified HHD. Deployment shift is selected at HOTO time using the active server-time windows.</p>
            <Field label="Verified HHD Serial"><select className={inputCls} value={serial} onChange={e=>chooseSerial(e.target.value)}>{siteDevices.map(d=><option key={d.serial} value={d.serial}>{d.serial} · {statusInfo(d)[0]}</option>)}</select></Field>
            <Field label="Receiving GC / TL ID"><input className={inputCls} value={gc} onChange={e=>setGc(e.target.value.toUpperCase())}/></Field>
            <div className="mt-3 rounded-xl bg-slate-50 p-3 text-sm">Selected deployment shift: <b>{effectiveShift||'Select overlap shift'}</b>. Previous deployment shift remains in history.</div>
            <button className={`mt-3 ${buttonPrimary}`} onClick={handover} disabled={!effectiveShift}>Confirm HOTO to GC / TL</button>
          </Card>
          <Card><div className="mb-3 flex items-center gap-2"><RefreshCw className="text-amber-700"/><h2 className="font-bold">Shift-end takeover to Operations</h2></div>
            <p className="mb-3 text-sm text-slate-600">Takeover shift is inherited from the active HHD deployment, not from the overlapping clock selection.</p>
            <Field label="HHD currently with GC / TL"><select className={inputCls} value={serial} onChange={e=>chooseSerial(e.target.value)}>{siteDevices.filter(d=>d.status==='with_gc').map(d=><option key={d.serial} value={d.serial}>{d.serial} · Shift {d.deployedShift} · {d.holder}</option>)}</select></Field>
            <button className={`mt-3 ${buttonSecondary}`} onClick={takeover}>Takeover into Operations</button>
          </Card>
        </div>}
        {tab==='swap'&&<div className="grid gap-4 xl:grid-cols-2">
          <Card><div className="mb-3 flex items-center gap-2"><ArrowLeftRight className="text-emerald-700"/><h2 className="font-bold">Custodian-only mid-shift swap</h2></div>
            <p className="mb-3 text-sm text-slate-600">The existing deployment shift is inherited and cannot be changed by a swap. No separate verification cycle is opened.</p>
            <Field label="HHD currently with GC/TL"><select className={inputCls} value={serial} onChange={e=>chooseSerial(e.target.value)}>{siteDevices.filter(d=>d.status==='with_gc').map(d=><option key={d.serial} value={d.serial}>{d.serial} · Shift {d.deployedShift} · {d.holder}</option>)}</select></Field>
            <Field label="Incoming GC / TL ID"><input className={inputCls} value={newGc} onChange={e=>setNewGc(e.target.value.toUpperCase())}/></Field>
            <div className="mt-3"><Badge tone="info">Shift stays {device?.deployedShift||'—'}</Badge></div>
            <button className={`mt-3 ${buttonPrimary}`} onClick={swap} disabled={!activeShifts.length}>Confirm mid-shift swap</button>
          </Card>
          <Card><h2 className="mb-3 font-bold">Swap controls</h2><ul className="space-y-2 text-sm text-slate-600"><li>• Only Custodian role can execute a mid-shift swap.</li><li>• The HHD must have exactly one active GC/TL deployment.</li><li>• The incoming GC/TL cannot already hold another active HHD.</li><li>• Shift identity and business date remain unchanged.</li></ul></Card>
        </div>}
        {tab==='damage'&&<div className="grid gap-4 xl:grid-cols-2">
          <Card><div className="mb-3 flex items-center gap-2"><Wrench className="text-rose-700"/><h2 className="font-bold">Operations Damage Inventory</h2></div>
            <p className="mb-3 text-sm text-slate-600">Custodian scans a physically present HHD from any operational stage. The current GC/TL assignment is closed and the HHD is quarantined in Operations Damage Inventory.</p>
            <Field label="Physically scan HHD Serial / IMEI" hint="The Custodian must have the physical HHD in hand before reporting damage."><input className={inputCls} list="damage-hhd-options" value={serial} onChange={e=>chooseSerial(e.target.value.toUpperCase())} placeholder="Scan barcode or enter IMEI"/><datalist id="damage-hhd-options">{siteDevices.filter(d=>['ops_pending','verified_ready','with_gc'].includes(d.status)).map(d=><option key={d.serial} value={d.serial}>{d.imei}</option>)}</datalist></Field>
            <Field label="Condition"><select className={inputCls} value={condition} onChange={e=>setCondition(e.target.value)}><option value="damaged_not_working">Damaged + Not working</option><option value="damaged_working">Damaged but working</option><option value="good_not_working">Good physically, Not working</option></select></Field>
            <Field label="Damage / issue remarks"><textarea className={inputCls} rows="3" value={damageNote} onChange={e=>setDamageNote(e.target.value)}/></Field>
            <button className={`mt-3 ${buttonPrimary}`} onClick={reportDamage}>Scan & move to Damage Inventory</button>
          </Card>
          <Card><h2 className="mb-3 font-bold">Repair STO to Site IT</h2>
            <p className="mb-3 text-sm text-slate-600">Asset Manager sends a quarantined HHD through a damage-repair STO. Site IT receives the repaired HHD back into Operations; the next verification cycle is mandatory.</p>
            <Field label="Damage inventory HHD"><select className={inputCls} value={serial} onChange={e=>chooseSerial(e.target.value)}>{siteDevices.filter(d=>d.status==='damage_inventory'||d.status==='in_transit_site_it').map(d=><option key={d.serial} value={d.serial}>{d.serial} · {statusInfo(d)[0]}</option>)}</select></Field>
            <div className="flex flex-wrap gap-2"><button className={buttonSecondary} onClick={sendDamageToIt}>Send to Site IT (Asset Manager)</button><button className={buttonSecondary} onClick={returnFromIt}>Receive repaired (Site IT)</button></div>
          </Card>
          <Card className="xl:col-span-2"><h2 className="mb-3 font-bold">Damage inventory register</h2><DeviceTable rows={siteDevices.filter(d=>['damage_inventory','in_transit_site_it'].includes(d.status))}/></Card>
        </div>}
        {tab==='admin'&&<div className="grid gap-4 xl:grid-cols-2">
          <Card><div className="mb-3 flex items-center gap-2"><Settings2 className="text-emerald-700"/><h2 className="font-bold">Site-wise shift configuration</h2></div>
            <p className="mb-3 text-sm text-slate-600">Changes create a new effective-dated schedule version. Historical transactions retain the configuration version used at the time.</p>
            <Field label="Effective from (Kolkata)"><input className={inputCls} type="datetime-local" value={effectiveFrom} onChange={e=>setEffectiveFrom(e.target.value)}/></Field>
            <div className="mt-3 space-y-3">{['A','B','C'].map(code=><div key={code} className="grid grid-cols-[70px_1fr_1fr] items-center gap-2 rounded-xl bg-slate-50 p-3"><b>Shift {code}</b><Field label="Start"><input className={inputCls} type="time" value={newShift[code].start} onChange={e=>setNewShift(p=>({...p,[code]:{...p[code],start:e.target.value}}))}/></Field><Field label="End"><input className={inputCls} type="time" value={newShift[code].end} onChange={e=>setNewShift(p=>({...p,[code]:{...p[code],end:e.target.value}}))}/></Field></div>)}</div>
            <button className={`mt-3 ${buttonPrimary}`} onClick={saveSchedule}>Save new schedule version</button>
          </Card>
          <Card><h2 className="mb-3 font-bold">Schedule history · {site}</h2><div className="space-y-2">{scheduleVersions.map(v=><div key={v.version} className="rounded-xl border border-slate-200 p-3"><div className="flex justify-between gap-2"><b>Version {v.version}</b><Badge tone="info">{v.effectiveFrom}</Badge></div><div className="mt-2 grid grid-cols-3 gap-2 text-xs text-slate-600">{v.shifts.map(s=><div key={s.code} className="rounded-lg bg-slate-50 p-2"><b>{s.code}</b><div>{s.start}–{s.end}</div></div>)}</div><div className="mt-2 text-xs text-slate-400">Created by {v.createdBy}</div></div>)}</div></Card>
        </div>}
        {tab==='history'&&<Card><div className="mb-3 flex items-center justify-between"><h2 className="font-bold">Lifecycle audit trail</h2><Badge tone="info">{data.activity.filter(a=>a.site===site).length} events</Badge></div><div className="overflow-x-auto"><table className="w-full min-w-[650px] text-sm"><thead><tr className="border-b text-left text-xs uppercase text-slate-500"><th className="p-2">Time</th><th className="p-2">HHD</th><th className="p-2">Action</th><th className="p-2">Actor</th><th className="p-2">Details</th></tr></thead><tbody>{data.activity.filter(a=>a.site===site).map(a=><tr key={a.id} className="border-b"><td className="p-2 whitespace-nowrap">{a.time}</td><td className="p-2 font-mono">{a.serial}</td><td className="p-2">{a.action}</td><td className="p-2">{a.actor}</td><td className="p-2 text-slate-500">{a.details}</td></tr>)}</tbody></table></div></Card>}
      </section>
    </main>
    <footer className="mx-auto max-w-7xl px-4 pb-8 text-xs text-slate-400">Cost-free isolated preview · sample data only · browser-local persistence · no Supabase calls · no production writes.</footer>
  </div>;
}
function DeviceTable({rows}) {
  if(!rows.length)return <div className="rounded-xl bg-slate-50 p-6 text-center text-sm text-slate-500">No devices in this category.</div>;
  return <div className="overflow-x-auto"><table className="w-full min-w-[600px] text-sm"><thead><tr className="border-b text-left text-xs uppercase text-slate-500"><th className="p-2">HHD serial</th><th className="p-2">IMEI</th><th className="p-2">Status</th><th className="p-2">Shift</th><th className="p-2">Holder</th><th className="p-2">Source / condition</th></tr></thead><tbody>{rows.map(d=><tr key={d.serial} className="border-b last:border-0"><td className="p-2 font-mono">{d.serial}</td><td className="p-2 font-mono">{d.imei}</td><td className="p-2"><Badge tone={statusInfo(d)[1]}>{statusInfo(d)[0]}</Badge></td><td className="p-2">{d.deployedShift||d.previousShift||d.verificationShift||'—'}</td><td className="p-2">{d.holder||'Operations'}</td><td className="p-2 text-slate-500">{d.source} · {human(d.condition)}</td></tr>)}</tbody></table></div>;
}
