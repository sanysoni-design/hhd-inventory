import { useMemo, useState } from 'react';
import { AlertTriangle, ArrowLeftRight, CheckCircle2, RotateCcw, ShieldCheck, Wrench } from 'lucide-react';

const physicalOptions = ['Screen/display damaged','Body/casing damaged','Button/key damaged','Charging port damaged','Battery physically damaged','Connector/cover damaged','Other physical damage'];
const functionalOptions = ['Not powering on','Display not working','Scanner not working','Charging not working','Battery issue','Button/key not working','Connectivity issue','Intermittent functioning','Other functional issue'];
const initial = [
 {serial:'TAU-HHD-001',imei:'867530900001001',holder:'Operations Stock',state:'available',physical:'good',functional:'working',pd:'',fd:''},
 {serial:'TAU-HHD-002',imei:'867530900001002',holder:'GC · Rakesh Kumar',state:'assigned',physical:'good',functional:'working',pd:'',fd:''},
 {serial:'TAU-HHD-003',imei:'867530900001003',holder:'Operations Stock',state:'available',physical:'damaged',functional:'working',pd:'Body/casing damaged',fd:''},
 {serial:'TAU-HHD-004',imei:'867530900001004',holder:'GC · Amit Singh',state:'assigned',physical:'good',functional:'not_working',pd:'',fd:'Scanner not working'}
];
const label = v => ({good:'Good',damaged:'Damage',working:'Working',not_working:'Non-working'}[v] || v);
const tag = v => 'inline-flex rounded-full px-2 py-1 text-xs font-semibold ' + (['quarantined','damaged','not_working'].includes(v) ? 'bg-amber-100 text-amber-800' : ['available','good','working'].includes(v) ? 'bg-emerald-100 text-emerald-800' : 'bg-slate-100 text-slate-700');

export default function HotoConditionPreview() {
 const [devices,setDevices]=useState(initial),[selected,setSelected]=useState(initial[0].serial),[flow,setFlow]=useState('handover');
 const [physical,setPhysical]=useState('good'),[functional,setFunctional]=useState('working'),[pd,setPd]=useState(''),[fd,setFd]=useState(''),[remarks,setRemarks]=useState('');
 const [events,setEvents]=useState([]),[tab,setTab]=useState('hoto'),[message,setMessage]=useState('');
 const [rp,setRp]=useState('good'),[rf,setRf]=useState('working'),[rpd,setRpd]=useState(''),[rfd,setRfd]=useState(''),[reason,setReason]=useState('Device tested after repair; verified working.');
 const device=devices.find(d=>d.serial===selected)||devices[0];
 const counts=useMemo(()=>({all:devices.length,assigned:devices.filter(d=>d.state==='assigned').length,available:devices.filter(d=>d.state==='available').length,quarantined:devices.filter(d=>d.state==='quarantined').length}),[devices]);
 const choose=serial=>{const d=devices.find(x=>x.serial===serial);setSelected(serial);setPhysical(d.physical);setFunctional(d.functional);setPd(d.pd);setFd(d.fd);setRp(d.physical);setRf(d.functional);setRpd(d.pd);setRfd(d.fd);setMessage('');};
 const saveDevice=next=>setDevices(rows=>rows.map(d=>d.serial===next.serial?next:d));
 const addEvent=e=>setEvents(rows=>[e,...rows]);
 const hoto=()=>{
  if(physical==='damaged'&&!pd){setMessage('Select detailed damage condition.');return;}
  if(functional==='not_working'&&!fd){setMessage('Select detailed functional condition.');return;}
  if(flow==='handover'&&device.state!=='available'){setMessage('Demo guard: handover requires available Operations stock.');return;}
  if(flow==='takeover'&&device.state!=='assigned'){setMessage('Demo guard: takeover requires a GC/TL-assigned device.');return;}
  const state=flow==='handover'?'assigned':functional==='not_working'?'quarantined':'available';
  const next={...device,physical,functional,pd:physical==='damaged'?pd:'',fd:functional==='not_working'?fd:'',state,holder:flow==='handover'?'GC · Demo Operator':'Operations Stock'};
  saveDevice(next);addEvent({id:'SIM-'+(events.length+1),at:new Date().toLocaleString(),action:flow,device:device.serial,physical,functional,pd:next.pd,fd:next.fd,state,remarks});
  setMessage(flow==='takeover'&&state==='quarantined'?'Takeover completed. HHD received into Operations and flagged QUARANTINED. HOTO was not blocked.':'HOTO completed. Condition snapshot saved in the simulated audit trail.');setTab('history');
 };
 const reconcile=()=>{
  if(device.holder!=='Operations Stock'||!['available','quarantined'].includes(device.state)){setMessage('Protected: reconciliation only accepts Operations stock in Available or Quarantined state.');return;}
  if(rp==='damaged'&&!rpd){setMessage('Select detailed damage condition.');return;}
  if(rf==='not_working'&&!rfd){setMessage('Select detailed functional condition.');return;}
  const state=rf==='not_working'?'quarantined':'available',next={...device,physical:rp,functional:rf,pd:rp==='damaged'?rpd:'',fd:rf==='not_working'?rfd:'',state};
  saveDevice(next);addEvent({id:'REC-'+(events.length+1),at:new Date().toLocaleString(),action:'reconciliation',device:device.serial,physical:rp,functional:rf,pd:next.pd,fd:next.fd,state,remarks:reason});
  setMessage(state==='available'?'Reconciliation saved. Device is Working and Available again.':'Reconciliation saved. Device remains Quarantined while Non-working.');setTab('history');
 };
 const reset=()=>{setDevices(initial);setEvents([]);choose(initial[0].serial);setFlow('handover');setTab('hoto');setMessage('Demo reset.');};
 const select=(title,value,set,options)=> <label className="block text-sm font-semibold text-slate-700">{title}<select className="mt-1 w-full rounded-lg border border-slate-300 bg-white p-3" value={value} onChange={e=>set(e.target.value)}><option value="">Select an option</option>{options.map(o=><option key={o}>{o}</option>)}</select></label>;
 const tile=(title,value,set,options)=> <div className="rounded-xl border border-slate-200 p-3"><div className="font-semibold mb-2">{title}</div><div className="grid grid-cols-2 gap-2">{options.map(o=><button key={o} onClick={()=>set(o)} className={'rounded-lg border p-3 text-sm font-bold '+(value===o?'border-teal-600 bg-teal-50 text-teal-800':'border-slate-200 bg-white')}>{label(o)}</button>)}</div></div>;
 return <main className="min-h-screen bg-slate-100 p-4 md:p-8 text-slate-800"><div className="mx-auto max-w-6xl">
  <header className="flex flex-wrap items-start justify-between gap-3"><div><div className="text-xs font-bold tracking-widest text-slate-500">HHD TRACKING · SANDBOX</div><h1 className="text-3xl font-bold mt-1">HOTO Condition Capture Preview</h1><p className="text-slate-500 mt-1">Interactive test model using synthetic devices only.</p></div><span className="rounded-full bg-amber-100 px-3 py-2 text-xs font-bold text-amber-800">TEST MODE · NO LIVE DATA</span></header>
  <section className="grid grid-cols-2 md:grid-cols-4 gap-3 my-6">{[['Demo HHDs',counts.all],['With GC/TL',counts.assigned],['Operations available',counts.available],['Quarantined',counts.quarantined]].map(x=><div key={x[0]} className="rounded-xl bg-white p-4 border border-slate-200"><div className="text-xs text-slate-500">{x[0]}</div><div className="text-3xl font-bold">{x[1]}</div></div>)}</section>
  <nav className="flex flex-wrap gap-2 mb-4"><button className={'rounded-lg px-4 py-2 font-semibold '+(tab==='hoto'?'bg-slate-800 text-white':'bg-white')} onClick={()=>{setTab('hoto');setMessage('')}}>HOTO simulation</button><button className={'rounded-lg px-4 py-2 font-semibold '+(tab==='reconcile'?'bg-slate-800 text-white':'bg-white')} onClick={()=>{setTab('reconcile');setMessage('')}}>Operations reconciliation</button><button className={'rounded-lg px-4 py-2 font-semibold '+(tab==='history'?'bg-slate-800 text-white':'bg-white')} onClick={()=>setTab('history')}>Audit history ({events.length})</button><button className="rounded-lg bg-white px-4 py-2 font-semibold" onClick={reset}><RotateCcw size={15} className="inline mr-1"/>Reset demo</button></nav>
  {message&&<div className="rounded-lg bg-emerald-50 border border-emerald-200 p-3 text-sm mb-4">{message}</div>}
  {(tab==='hoto'||tab==='reconcile')&&<div className="grid md:grid-cols-[300px_1fr] gap-4">
   <section className="rounded-xl bg-white border border-slate-200 p-4"><h2 className="font-bold text-lg mb-3">Select demo HHD</h2>{devices.map(d=><button key={d.serial} onClick={()=>choose(d.serial)} className={'w-full text-left rounded-lg border p-3 mb-2 '+(selected===d.serial?'border-teal-600 bg-teal-50':'border-slate-200')}><b className="block">{d.serial}</b><small className="text-slate-500">{d.imei}</small><div className="flex gap-1 flex-wrap mt-2"><span className={tag(d.state)}>{d.state}</span><span className={tag(d.functional)}>{label(d.functional)}</span></div><small className="block text-slate-500 mt-1">{d.holder}</small></button>)}</section>
   <section className="rounded-xl bg-white border border-slate-200 p-5">
    {tab==='hoto'?<><div className="flex flex-wrap justify-between gap-3 items-center"><h2 className="text-xl font-bold">Condition assessment & HOTO confirmation</h2><select className="border rounded-lg p-2" value={flow} onChange={e=>setFlow(e.target.value)}><option value="handover">Handover to GC/TL</option><option value="takeover">Takeover from GC/TL</option></select></div><p className="text-sm text-slate-500 my-2">Current holder: {device.holder}. Existing live identity and HHD validation would run before this screen.</p>
     <div className="grid sm:grid-cols-2 gap-3 mt-4">{tile('Physical Condition',physical,setPhysical,['good','damaged'])}{tile('Functional Condition',functional,setFunctional,['working','not_working'])}
      {physical==='damaged'&&<div className="sm:col-span-2 rounded-xl bg-slate-50 p-3">{select('Detailed Damage Condition',pd,setPd,physicalOptions)}</div>}
      {functional==='not_working'&&<div className="sm:col-span-2 rounded-xl bg-slate-50 p-3">{select('Detailed Functional Condition',fd,setFd,functionalOptions)}</div>}
     </div>
     {functional==='not_working'&&<div className="mt-3 rounded-lg bg-amber-50 border border-amber-200 p-3 text-sm text-amber-900"><AlertTriangle className="inline mr-1" size={16}/>Non-working is allowed with warning. Takeover completes and Operations stock becomes Quarantined.</div>}
     {physical==='damaged'&&functional==='working'&&<div className="mt-3 rounded-lg bg-blue-50 p-3 text-sm text-blue-900">Physical damage alone does not quarantine a working HHD.</div>}
     <label className="block mt-4 text-sm font-semibold">Remarks (optional)<textarea rows="2" className="mt-1 w-full rounded-lg border p-3" value={remarks} onChange={e=>setRemarks(e.target.value)} placeholder="Transaction remarks"/></label>
     <button onClick={hoto} className="mt-4 rounded-lg bg-teal-700 text-white font-bold px-5 py-3"><CheckCircle2 size={16} className="inline mr-2"/>Confirm {flow}</button>
    </>:<><h2 className="text-xl font-bold">Operations Stock Reconciliation</h2><div className="rounded-lg bg-blue-50 p-3 text-sm my-3">Only Operations stock in Available or Quarantined state can be reconciled. Assigned GC/TL devices and structural states (In-transit, Lost, Retired, Maintenance) are protected.</div>
     <div className="grid sm:grid-cols-2 gap-3">{tile('Physical Condition',rp,setRp,['good','damaged'])}{tile('Functional Condition',rf,setRf,['working','not_working'])}{rp==='damaged'&&<div className="sm:col-span-2">{select('Detailed Damage Condition',rpd,setRpd,physicalOptions)}</div>}{rf==='not_working'&&<div className="sm:col-span-2">{select('Detailed Functional Condition',rfd,setRfd,functionalOptions)}</div>}</div>
     <label className="block mt-3 text-sm font-semibold">Reconciliation reason / repair evidence<textarea rows="2" className="mt-1 w-full rounded-lg border p-3" value={reason} onChange={e=>setReason(e.target.value)}/></label>
     <button onClick={reconcile} className="mt-4 rounded-lg bg-teal-700 text-white font-bold px-5 py-3"><Wrench size={16} className="inline mr-2"/>Save reconciliation</button>
    </>}
   </section></div>}
  {tab==='history'&&<section className="rounded-xl bg-white border border-slate-200 p-4 overflow-x-auto"><h2 className="text-xl font-bold mb-3">Condition & movement audit trail</h2><table className="w-full text-sm"><thead><tr className="text-left text-xs text-slate-500"><th className="p-2">Ref</th><th>Time</th><th>Action</th><th>HHD</th><th>Condition</th><th>Details</th><th>Stock state</th><th>Remarks</th></tr></thead><tbody>{events.map(e=><tr key={e.id} className="border-t"><td className="p-2">{e.id}</td><td>{e.at}</td><td>{e.action}</td><td>{e.device}</td><td>{label(e.physical)} / {label(e.functional)}</td><td>{[e.pd,e.fd].filter(Boolean).join('; ')||'—'}</td><td>{e.state}</td><td>{e.remarks||'—'}</td></tr>)}{!events.length&&<tr><td colSpan="8" className="p-4 text-slate-500">No simulated events yet.</td></tr>}</tbody></table></section>}
  <section className="rounded-xl bg-white border border-slate-200 p-4 mt-4"><h2 className="font-bold text-lg mb-3"><ShieldCheck className="inline mr-2"/>Built-in protection rules</h2><div className="grid md:grid-cols-2 gap-2 text-sm"><p className="bg-slate-50 rounded-lg p-3">1. Condition assessment does not block an otherwise valid HOTO.</p><p className="bg-slate-50 rounded-lg p-3">2. Damage + Working remains eligible; physical damage alone does not quarantine.</p><p className="bg-slate-50 rounded-lg p-3">3. Non-working at takeover completes HOTO and sets Operations stock to Quarantined.</p><p className="bg-slate-50 rounded-lg p-3">4. Reconciliation can restore Working + Available for eligible Operations stock.</p><p className="bg-slate-50 rounded-lg p-3">5. Assigned and structural states are protected from stock reconciliation.</p><p className="bg-slate-50 rounded-lg p-3">6. Legacy detailed conditions remain blank; no historical backfill.</p></div></section>
  <p className="text-xs text-slate-500 mt-4">All records are synthetic browser state. No Supabase writes, Google Drive writes, migrations or production HOTO actions occur.</p>
 </div></main>;
}