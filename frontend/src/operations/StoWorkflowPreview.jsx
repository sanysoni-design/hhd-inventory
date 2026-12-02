import { useMemo, useState } from 'react';
import { Boxes, Package, ArrowLeftRight, ClipboardCheck, FileSpreadsheet, ScanLine, ChevronRight, CheckCircle2, AlertTriangle, Plus, Trash2, ArrowLeft, RotateCcw } from 'lucide-react';

const initialProducts = [
  { id: 'P-001', name: 'Zebra TC21', type: 'HHD', category: 'Handheld Device', model: 'TC21', brand: 'Zebra', cost: 18000 },
  { id: 'P-002', name: 'Zebra TC26', type: 'HHD', category: 'Handheld Device', model: 'TC26', brand: 'Zebra', cost: 22000 },
];
const initialInventory = [
  { imei: '356789012345671', serial: 'TC21-001', product: 'Zebra TC21', condition: 'Good', owner: 'Site IT', site: 'Tauru DC', status: 'Available' },
  { imei: '356789012345672', serial: 'TC21-002', product: 'Zebra TC21', condition: 'Fair', owner: 'Site IT', site: 'Tauru DC', status: 'Available' },
  { imei: '356789012345673', serial: 'TC26-003', product: 'Zebra TC26', condition: 'Good', owner: 'Site IT', site: 'Tauru DC', status: 'Available' },
  { imei: '356789012345674', serial: 'TC21-004', product: 'Zebra TC21', condition: 'Good', owner: 'Operations', site: 'Tauru DC', status: 'Available' },
];
const sites = ['Tauru DC', 'Bilaspur DC', 'Bamnoli DC'];
const conditions = ['Good', 'Fair', 'Damaged'];
const card = 'rounded-xl border border-slate-200 bg-white p-4 shadow-sm';
const field = 'w-full rounded-lg border border-slate-300 bg-white px-3 py-2.5 text-sm outline-none focus:border-teal-600 focus:ring-2 focus:ring-teal-100';
const btn = 'inline-flex items-center justify-center gap-2 rounded-lg bg-teal-700 px-4 py-2.5 text-sm font-semibold text-white hover:bg-teal-800 disabled:cursor-not-allowed disabled:opacity-40';
const secondary = 'inline-flex items-center justify-center gap-2 rounded-lg border border-slate-300 bg-white px-4 py-2.5 text-sm font-semibold text-slate-700 hover:bg-slate-50 disabled:opacity-40';
function csvRows(text) {
  return text.trim().split(/\r?\n/).slice(1).filter(Boolean).map(line => line.split(',').map(x => x.trim()));
}
function StepHeader({ steps, step }) {
  return <div className="mb-5 grid grid-cols-2 gap-2 sm:grid-cols-4">{steps.map((s, i) => <div key={s} className={`rounded-lg px-3 py-2 text-xs font-semibold ${i === step ? 'bg-teal-700 text-white' : i < step ? 'bg-teal-50 text-teal-800' : 'bg-slate-100 text-slate-500'}`}><span className="mr-2">{i < step ? '✓' : i + 1}</span>{s}</div>)}</div>;
}
function Label({ children }) { return <label className="mb-1.5 block text-xs font-bold uppercase tracking-wide text-slate-500">{children}</label>; }
function Notice({ children, error = false }) { return children ? <div className={`rounded-lg border p-3 text-sm ${error ? 'border-red-200 bg-red-50 text-red-700' : 'border-teal-200 bg-teal-50 text-teal-800'}`}>{children}</div> : null; }

export default function StoWorkflowPreview() {
  const [role, setRole] = useState('Site IT');
  const [site, setSite] = useState('Tauru DC');
  const [page, setPage] = useState('Inventory');
  const [step, setStep] = useState(0);
  const [products, setProducts] = useState(initialProducts);
  const [inventory, setInventory] = useState(initialInventory);
  const [orders, setOrders] = useState([
    { id: 'STO-001', from: 'Site IT', fromSite: 'Tauru DC', to: 'Site IT', toSite: 'Bilaspur DC', status: 'Dispatched', items: [{ ...initialInventory[0] }] },
    { id: 'STO-002', from: 'Site IT', fromSite: 'Tauru DC', to: 'Operations', toSite: 'Tauru DC', status: 'Dispatched', items: [{ ...initialInventory[1] }] },
  ]);
  const [requests, setRequests] = useState([]);
  const [notice, setNotice] = useState('Demo mode: changes stay in this browser session and do not update production data.');
  const [product, setProduct] = useState({ name: '', type: 'HHD', category: 'Handheld Device', model: '', brand: '', cost: '' });
  const [stockOwner, setStockOwner] = useState('Site IT');
  const [mode, setMode] = useState('Scan / enter');
  const [scan, setScan] = useState({ imei: '', serial: '', product: initialProducts[0].name, condition: 'Good' });
  const [batch, setBatch] = useState([]);
  const [csv, setCsv] = useState('IMEI,Serial,Product,Condition\n356789012345681,TC21-011,Zebra TC21,Good\n356789012345682,TC26-012,Zebra TC26,Fair');
  const [errors, setErrors] = useState([]);
  const [source, setSource] = useState('Site IT');
  const [destinationType, setDestinationType] = useState('Site IT');
  const [destinationSite, setDestinationSite] = useState('Bilaspur DC');
  const [stoMode, setStoMode] = useState('Scan / enter');
  const [stoScan, setStoScan] = useState({ imei: '', serial: '', condition: 'Good' });
  const [stoItems, setStoItems] = useState([]);
  const [stoCsv, setStoCsv] = useState('IMEI,Serial,Condition\n356789012345671,TC21-001,Good');
  const [receiveId, setReceiveId] = useState('');
  const [receiveMode, setReceiveMode] = useState('Select devices');
  const [receiptConditions, setReceiptConditions] = useState({});
  const [request, setRequest] = useState({ qty: '1', reason: 'Additional HHD required for shift operations.' });

  const isSiteIT = role === 'Site IT';
  const isOperations = role === 'Operations';
  const canMaintain = isSiteIT || isOperations || role === 'Administrator';
  const canDispatch = canMaintain;
  const canReceive = canMaintain || role === 'Asset Manager' || role === 'Custodian';
  const ownerDevices = inventory.filter(d => d.owner === stockOwner && d.site === site && d.status === 'Available');
  const sourceDevices = inventory.filter(d => d.owner === source && d.site === site && d.status === 'Available');
  const incoming = orders.filter(o => o.status === 'Dispatched' && o.toSite === site && ((role === 'Site IT' && o.to === 'Site IT') || ((role === 'Operations' || role === 'Asset Manager' || role === 'Custodian') && o.to === 'Operations') || role === 'Administrator'));
  const selectedOrder = orders.find(o => o.id === receiveId);
  const pages = ['Master Product', 'Inventory', 'Create STO', 'Receive STO', 'Requests', 'Inventory Register'];
  const steps = page === 'Master Product' ? ['Product details', 'Specifications', 'Review'] : page === 'Inventory' ? ['Owner', 'Method', 'Add devices', 'Review'] : page === 'Create STO' ? ['Source', 'Destination', 'Method', 'Devices', 'Dispatch'] : ['Select', 'Method', 'Condition', 'Confirm'];
  const reset = () => { setStep(0); setBatch([]); setStoItems([]); setErrors([]); setNotice('Workflow restarted.'); };

  const addInventoryScan = () => {
    const key = scan.imei.trim() || scan.serial.trim();
    if (!key) return setNotice('Enter or scan an IMEI or serial number.');
    if (inventory.some(d => (scan.imei && d.imei === scan.imei) || (scan.serial && d.serial === scan.serial)) || batch.some(d => (scan.imei && d.imei === scan.imei) || (scan.serial && d.serial === scan.serial))) return setNotice('Duplicate IMEI or serial number. Device not added.');
    setBatch(v => [...v, { ...scan, owner: stockOwner, site, status: 'Available' }]);
    setScan(v => ({ ...v, imei: '', serial: '' }));
    setNotice('Device added to batch. Scan another device or review the batch.');
  };
  const validateInventoryCsv = () => {
    const errs = [], parsed = [];
    csvRows(csv).forEach((r, i) => {
      if (r.length !== 4) errs.push(`Row ${i + 2}: Expected 4 columns.`);
      else if (!r[0] && !r[1]) errs.push(`Row ${i + 2}: IMEI or serial required.`);
      else if (!conditions.includes(r[3])) errs.push(`Row ${i + 2}: Condition must be Good, Fair or Damaged.`);
      else if (!products.some(p => p.name.toLowerCase() === r[2].toLowerCase())) errs.push(`Row ${i + 2}: Product not in master: ${r[2]}.`);
      else if (inventory.some(d => (r[0] && d.imei === r[0]) || (r[1] && d.serial === r[1])) || parsed.some(d => (r[0] && d.imei === r[0]) || (r[1] && d.serial === r[1]))) errs.push(`Row ${i + 2}: Duplicate IMEI or serial.`);
      else parsed.push({ imei: r[0], serial: r[1], product: r[2], condition: r[3], owner: stockOwner, site, status: 'Available' });
    });
    setErrors(errs); setBatch(parsed); if (!errs.length && parsed.length) setStep(3); setNotice(errs.length ? 'Upload contains errors. No inventory has been submitted.' : `${parsed.length} rows validated.`);
  };
  const addStoScan = () => {
    const d = inventory.find(x => (stoScan.imei && x.imei === stoScan.imei) || (stoScan.serial && x.serial === stoScan.serial));
    if (!d) return setNotice('Device not found in source inventory. Select an available device.');
    if (d.owner !== source || d.site !== site || d.status !== 'Available') return setNotice('Device is not available in the selected source inventory.');
    if (stoItems.some(x => x.imei === d.imei)) return setNotice('Device already added to this STO.');
    setStoItems(v => [...v, { ...d, condition: stoScan.condition }]); setStoScan({ imei: '', serial: '', condition: 'Good' }); setNotice('Device added to STO.');
  };
  const validateStoCsv = () => {
    const errs = [], parsed = [];
    csvRows(stoCsv).forEach((r, i) => {
      if (r.length !== 3) errs.push(`Row ${i + 2}: Expected IMEI, Serial, Condition.`);
      else if (!conditions.includes(r[2])) errs.push(`Row ${i + 2}: Invalid condition.`);
      else {
        const d = inventory.find(x => (r[0] && x.imei === r[0]) || (r[1] && x.serial === r[1]));
        if (!d || d.owner !== source || d.site !== site || d.status !== 'Available') errs.push(`Row ${i + 2}: Device not available in source inventory.`);
        else if (parsed.some(x => x.imei === d.imei)) errs.push(`Row ${i + 2}: Duplicate device in upload.`);
        else parsed.push({ ...d, condition: r[2] });
      }
    });
    setErrors(errs); setStoItems(parsed); if (!errs.length && parsed.length) setStep(4); setNotice(errs.length ? 'Bulk validation failed. No dispatch was created.' : `${parsed.length} devices validated.`);
  };
  const createSto = () => {
    if (!stoItems.length) return setNotice('Add at least one device.');
    if (destinationType === 'Operations' && destinationSite !== site) return setNotice('Site IT may transfer to Operations only within its own site.');
    if (destinationType === 'Site IT' && destinationSite === site) return setNotice('Site IT to Site IT must be an inter-site transfer.');
    if (source === 'Site IT' && role !== 'Site IT' && role !== 'Administrator') return setNotice('Only Site IT can dispatch from Site IT inventory.');
    if (source === 'Operations' && role !== 'Operations' && role !== 'Administrator') return setNotice('Only authorised Operations users can dispatch from Operations inventory.');
    const id = `STO-${String(orders.length + 1).padStart(3, '0')}`;
    const items = stoItems.map(x => ({ ...x }));
    setOrders(v => [{ id, from: source, fromSite: site, to: destinationType, toSite: destinationSite, status: 'Dispatched', items }, ...v]);
    setInventory(v => v.map(d => items.some(x => x.imei === d.imei) ? { ...d, status: 'In Transit' } : d));
    setStoItems([]); setStep(0); setPage('Inventory Register'); setNotice(`${id} dispatched. No approval step was required.`);
  };
  const confirmReceipt = () => {
    if (!selectedOrder) return;
    const received = selectedOrder.items;
    setInventory(v => [...v.filter(d => !received.some(x => x.imei === d.imei)), ...received.map(d => ({ ...d, owner: selectedOrder.to, site: selectedOrder.toSite, status: 'Available', condition: receiptConditions[d.imei] || d.condition }))]);
    setOrders(v => v.map(o => o.id === receiveId ? { ...o, status: 'Received', items: o.items.map(d => ({ ...d, receiptCondition: receiptConditions[d.imei] || d.condition })) } : o));
    setNotice(`${receiveId} received. Destination stock and receipt condition updated.`); setStep(0); setPage('Inventory Register');
  };

  return <div className="min-h-screen bg-slate-50 text-slate-900">
    <div className="mx-auto max-w-7xl px-4 py-5 sm:px-6 lg:px-8">
      <div className="mb-5 flex flex-wrap items-center justify-between gap-3">
        <div><div className="flex items-center gap-2 text-xs font-bold uppercase tracking-[.18em] text-teal-700"><Boxes size={16}/> HHD Control · STO Preview</div><h1 className="mt-1 text-2xl font-bold tracking-tight">Inventory & Stock Transfers</h1><p className="mt-1 text-sm text-slate-500">Guided, role-based workflow · Interactive demo</p></div>
        <span className="rounded-full bg-amber-100 px-3 py-1.5 text-xs font-bold text-amber-800">Preview only · No production writes</span>
      </div>
      <div className="mb-5 grid gap-3 rounded-xl border border-slate-200 bg-white p-4 md:grid-cols-[1fr_1fr]">
        <div><Label>Preview role</Label><select className={field} value={role} onChange={e=>{setRole(e.target.value);reset();}}>{['Site IT','Operations','Asset Manager','Custodian','Administrator'].map(x=><option key={x}>{x}</option>)}</select></div>
        <div><Label>Current site</Label><select className={field} value={site} onChange={e=>{setSite(e.target.value);reset();}}>{sites.map(x=><option key={x}>{x}</option>)}</select></div>
      </div>
      <div className="mb-5 grid grid-cols-2 gap-2 sm:grid-cols-3 lg:grid-cols-6">{pages.map((p,i)=><button key={p} onClick={()=>{setPage(p);setStep(0);setNotice('Opened '+p+'.');}} className={`rounded-xl border px-3 py-3 text-left text-xs font-bold ${page===p?'border-teal-700 bg-teal-50 text-teal-900':'border-slate-200 bg-white text-slate-600 hover:bg-slate-50'}`}><span className="mb-1 block text-teal-700">{['01','02','03','04','05','06'][i]}</span>{p}</button>)}</div>
      <main className="rounded-2xl border border-slate-200 bg-white p-4 shadow-sm sm:p-6">
        <div className="mb-5 flex items-center justify-between gap-3"><div><h2 className="text-lg font-bold">{page}</h2><p className="text-xs text-slate-500">One decision per page · Continue to progress</p></div><button className={secondary} onClick={reset}><RotateCcw size={14}/> Restart</button></div>
        {page==='Master Product' && <>
          {!canMaintain ? <Notice error>Only authorised inventory roles can create products.</Notice> : <>
            <StepHeader steps={['Product details','Specifications','Review']} step={step}/>
            {step===0 && <div className="max-w-xl space-y-4"><div><Label>Product name *</Label><input className={field} value={product.name} onChange={e=>setProduct(v=>({...v,name:e.target.value}))} placeholder="e.g. Zebra TC21"/></div><div><Label>Product type *</Label><select className={field} value={product.type} onChange={e=>setProduct(v=>({...v,type:e.target.value}))}><option>HHD</option><option>Scanner</option><option>Mobile device</option><option>Other IT device</option></select></div><button className={btn} disabled={!product.name.trim()} onClick={()=>{const duplicate=products.some(p=>p.name.toLowerCase()===product.name.trim().toLowerCase());if(duplicate){setNotice('Duplicate product name exists.');return;}setStep(1);}}>Continue <ChevronRight size={16}/></button></div>}
            {step===1 && <div className="grid max-w-2xl gap-4 sm:grid-cols-2"><div><Label>Product category *</Label><select className={field} value={product.category} onChange={e=>setProduct(v=>({...v,category:e.target.value}))}><option>Handheld Device</option><option>Mobile Computer</option><option>Barcode Scanner</option><option>Other</option></select></div><div><Label>Brand *</Label><input className={field} value={product.brand} onChange={e=>setProduct(v=>({...v,brand:e.target.value}))}/></div><div><Label>Model *</Label><input className={field} value={product.model} onChange={e=>setProduct(v=>({...v,model:e.target.value}))}/></div><div><Label>Brand cost (₹) *</Label><input className={field} type="number" min="0" value={product.cost} onChange={e=>setProduct(v=>({...v,cost:e.target.value}))}/></div><div className="flex gap-2 sm:col-span-2"><button className={secondary} onClick={()=>setStep(0)}>Back</button><button className={btn} disabled={!product.brand.trim()||!product.model.trim()||product.cost===''||Number(product.cost)<0} onClick={()=>{const duplicate=products.some(p=>p.brand.toLowerCase()===product.brand.trim().toLowerCase()&&p.model.toLowerCase()===product.model.trim().toLowerCase());if(duplicate){setNotice('Brand + model already exists.');return;}setStep(2);}}>Review product</button></div></div>}
            {step===2 && <div className="max-w-xl space-y-3"><div className={card}>{Object.entries({...product,cost:'₹'+product.cost}).map(([k,v])=><div key={k} className="flex justify-between border-b py-2 text-sm last:border-0"><span className="capitalize text-slate-500">{k}</span><b>{v}</b></div>)}</div><div className="flex gap-2"><button className={secondary} onClick={()=>setStep(1)}>Back</button><button className={btn} onClick={()=>{setProducts(v=>[...v,{...product,id:'P-'+String(v.length+1).padStart(3,'0')}]);setProduct({name:'',type:'HHD',category:'Handheld Device',model:'',brand:'',cost:''});setStep(0);setNotice('Product created in preview catalogue.');}}>Create product</button></div></div>}
          </>}
        </>}
        {page==='Inventory' && <>
          {!canMaintain ? <Notice error>Inventory creation is not enabled for this role.</Notice> : <>
            <StepHeader steps={['Owner','Method','Add devices','Review']} step={step}/>
            {step===0 && <div className="max-w-xl space-y-4"><Label>Inventory owner</Label><div className="grid gap-2 sm:grid-cols-2">{['Site IT','Operations'].map(x=><button key={x} onClick={()=>setStockOwner(x)} className={`rounded-xl border p-4 text-left ${stockOwner===x?'border-teal-700 bg-teal-50':'border-slate-200'}`}><b>{x}</b><p className="mt-1 text-xs text-slate-500">{x} device stock</p></button>)}</div><button className={btn} onClick={()=>setStep(1)}>Continue</button></div>}
            {step===1 && <div className="max-w-xl space-y-4"><Label>How would you like to add devices?</Label>{['Scan / enter','Bulk Excel'].map(x=><button key={x} onClick={()=>setMode(x)} className={`block w-full rounded-xl border p-4 text-left ${mode===x?'border-teal-700 bg-teal-50':'border-slate-200'}`}><b>{x}</b><p className="text-xs text-slate-500">{x==='Scan / enter'?'Scan one or several devices into a batch.':'Upload a spreadsheet using the standard template.'}</p></button>)}<div className="flex gap-2"><button className={secondary} onClick={()=>setStep(0)}>Back</button><button className={btn} onClick={()=>setStep(2)}>Continue</button></div></div>}
            {step===2 && mode==='Scan / enter' && <div className="max-w-xl space-y-3"><div><Label>IMEI / barcode</Label><input className={field} value={scan.imei} onChange={e=>setScan(v=>({...v,imei:e.target.value}))} placeholder="Scan or enter IMEI"/></div><div><Label>Serial number</Label><input className={field} value={scan.serial} onChange={e=>setScan(v=>({...v,serial:e.target.value}))} placeholder="Scan or enter serial number"/></div><div><Label>Product master</Label><select className={field} value={scan.product} onChange={e=>setScan(v=>({...v,product:e.target.value}))}>{products.map(p=><option key={p.id}>{p.name}</option>)}</select></div><div><Label>Physical condition</Label><select className={field} value={scan.condition} onChange={e=>setScan(v=>({...v,condition:e.target.value}))}>{conditions.map(c=><option key={c}>{c}</option>)}</select></div><button className={btn} onClick={addInventoryScan}><Plus size={15}/> Add to batch</button><div className={card}><b>Batch queue · {batch.length}</b>{batch.map((d,i)=><div key={i} className="mt-2 flex items-center justify-between border-t pt-2 text-sm"><span>{d.serial||d.imei} · {d.product} · {d.condition}</span><button onClick={()=>setBatch(v=>v.filter((_,j)=>i!==j))}><Trash2 size={14}/></button></div>)}</div><button className={btn} disabled={!batch.length} onClick={()=>setStep(3)}>Review batch</button></div>}
            {step===2 && mode==='Bulk Excel' && <div className="max-w-2xl space-y-3"><div className="rounded-lg bg-slate-50 p-3 text-sm"><b>Template columns:</b> IMEI, Serial, Product, Condition <p className="text-xs text-slate-500">The production build will provide a downloadable .xlsx template. Paste CSV rows here for this interactive preview.</p></div><textarea className={field+' min-h-36 font-mono text-xs'} value={csv} onChange={e=>setCsv(e.target.value)}/><button className={btn} onClick={validateInventoryCsv}>Validate file</button>{errors.map((e,i)=><p key={i} className="text-xs text-red-700">{e}</p>)}</div>}
            {step===3 && <div className="max-w-2xl space-y-3"><h3 className="font-bold">Review {batch.length} devices · {stockOwner}</h3>{batch.map(d=><div key={d.imei||d.serial} className="rounded-lg border p-3 text-sm">{d.serial||d.imei} · {d.imei} · {d.product} · {d.condition}</div>)}<div className="flex gap-2"><button className={secondary} onClick={()=>setStep(2)}>Back</button><button className={btn} disabled={!batch.length} onClick={()=>{setInventory(v=>[...v,...batch]);setNotice(`${batch.length} devices added to ${stockOwner} inventory in preview.`);setBatch([]);setStep(0);setPage('Inventory Register');}}>Submit batch</button></div></div>}
          </>}
        </>}
        {page==='Create STO' && <>
          {!canDispatch ? <Notice error>Only the authorised source inventory team can create STOs.</Notice> : <>
            <StepHeader steps={['Source','Destination','Method','Devices','Dispatch']} step={step}/>
            {step===0 && <div className="max-w-xl space-y-3"><Label>Source inventory</Label>{(role==='Administrator'?['Site IT','Operations']:[role]).filter(x=>['Site IT','Operations'].includes(x)).map(x=><button key={x} onClick={()=>setSource(x)} className={`block w-full rounded-xl border p-4 text-left ${source===x?'border-teal-700 bg-teal-50':'border-slate-200'}`}><b>{x}</b><p className="text-xs text-slate-500">Available stock at {site}</p></button>)}<button className={btn} onClick={()=>setStep(1)}>Continue</button></div>}
            {step===1 && <div className="max-w-xl space-y-4"><Label>Destination department</Label>{['Site IT','Operations'].map(x=><button key={x} onClick={()=>setDestinationType(x)} className={`block w-full rounded-xl border p-4 text-left ${destinationType===x?'border-teal-700 bg-teal-50':'border-slate-200'}`}><b>{x}</b><p className="text-xs text-slate-500">{x==='Site IT'?'Inter-site transfer to another Site IT team.':'Transfer to Operations at the same site only.'}</p></button>)}<div><Label>Destination site</Label>{destinationType==='Operations'?<div className="rounded-lg bg-slate-100 p-3 text-sm font-semibold">{site} (same site, locked)</div>:<select className={field} value={destinationSite} onChange={e=>setDestinationSite(e.target.value)}>{sites.filter(s=>s!==site).map(s=><option key={s}>{s}</option>)}</select>}</div><Notice error={destinationType==='Operations'&&destinationSite!==site}>Operations transfers must remain at the source site.</Notice><div className="flex gap-2"><button className={secondary} onClick={()=>setStep(0)}>Back</button><button className={btn} disabled={destinationType==='Site IT'&&destinationSite===site} onClick={()=>setStep(2)}>Continue</button></div></div>}
            {step===2 && <div className="max-w-xl space-y-3"><Label>Device selection method</Label>{['Scan / enter','Select from inventory','Bulk Excel'].map(x=><button key={x} onClick={()=>setStoMode(x)} className={`block w-full rounded-xl border p-4 text-left ${stoMode===x?'border-teal-700 bg-teal-50':'border-slate-200'}`}><b>{x}</b></button>)}<div className="flex gap-2"><button className={secondary} onClick={()=>setStep(1)}>Back</button><button className={btn} onClick={()=>setStep(3)}>Continue</button></div></div>}
            {step===3 && stoMode==='Scan / enter' && <div className="max-w-xl space-y-3"><div><Label>IMEI / barcode</Label><input className={field} value={stoScan.imei} onChange={e=>setStoScan(v=>({...v,imei:e.target.value}))}/></div><div><Label>Serial number</Label><input className={field} value={stoScan.serial} onChange={e=>setStoScan(v=>({...v,serial:e.target.value}))}/></div><div><Label>Physical condition at dispatch</Label><select className={field} value={stoScan.condition} onChange={e=>setStoScan(v=>({...v,condition:e.target.value}))}>{conditions.map(c=><option key={c}>{c}</option>)}</select></div><button className={btn} onClick={addStoScan}><Plus size={15}/> Add device</button><div className={card}><b>STO device list · {stoItems.length}</b>{stoItems.map(d=><div key={d.imei} className="mt-2 border-t pt-2 text-sm">{d.serial} · {d.imei} · {d.condition}</div>)}</div><button className={btn} disabled={!stoItems.length} onClick={()=>setStep(4)}>Review</button></div>}
            {step===3 && stoMode==='Select from inventory' && <div className="max-w-xl space-y-3">{sourceDevices.map(d=><label key={d.imei} className="flex items-center gap-3 rounded-lg border p-3 text-sm"><input type="checkbox" checked={stoItems.some(x=>x.imei===d.imei)} onChange={e=>setStoItems(v=>e.target.checked?[...v,d]:v.filter(x=>x.imei!==d.imei))}/><span><b>{d.serial}</b><small className="block text-slate-500">{d.imei} · {d.product} · {d.condition}</small></span></label>)}{!sourceDevices.length&&<Notice>No available devices in this inventory.</Notice>}<button className={btn} disabled={!stoItems.length} onClick={()=>setStep(4)}>Review selected</button></div>}
            {step===3 && stoMode==='Bulk Excel' && <div className="max-w-2xl space-y-3"><div className="rounded-lg bg-slate-50 p-3 text-sm"><b>Template:</b> IMEI, Serial, Condition <p className="text-xs text-slate-500">Paste CSV rows from the downloaded Excel template in the live implementation.</p></div><textarea className={field+' min-h-32 font-mono text-xs'} value={stoCsv} onChange={e=>setStoCsv(e.target.value)}/><button className={btn} onClick={validateStoCsv}>Validate upload</button>{errors.map((e,i)=><p key={i} className="text-xs text-red-700">{e}</p>)}</div>}
            {step===4 && <div className="max-w-2xl space-y-3"><div className={card}><b>Transfer summary</b><p className="mt-2 text-sm">From: {source} · {site}</p><p className="text-sm">To: {destinationType} · {destinationType==='Operations'?site:destinationSite}</p><p className="text-sm">Devices: {stoItems.length}</p>{stoItems.map(d=><p key={d.imei} className="mt-2 border-t pt-2 text-sm">{d.serial} · {d.imei} · Dispatch condition: {d.condition}</p>)}</div><Notice>No approval required. Devices are reserved and marked in transit on dispatch.</Notice><div className="flex gap-2"><button className={secondary} onClick={()=>setStep(3)}>Back</button><button className={btn} disabled={!stoItems.length} onClick={createSto}>Create and dispatch STO</button></div></div>}
          </>}
        </>}
        {page==='Receive STO' && <>
          {!canReceive ? <Notice error>Receipt permission is restricted to authorised destination site users.</Notice> : <>
            <StepHeader steps={['Select STO','Receipt method','Condition','Confirm']} step={step}/>
            {step===0 && <div className="max-w-2xl space-y-3">{incoming.map(o=><button key={o.id} onClick={()=>{setReceiveId(o.id);setReceiptConditions({});setStep(1);}} className="block w-full rounded-xl border p-4 text-left hover:border-teal-600"><div className="flex justify-between"><b>{o.id}</b><span className="rounded-full bg-amber-100 px-2 py-1 text-xs text-amber-800">Dispatched · Awaiting receipt</span></div><p className="mt-1 text-sm">{o.from} · {o.fromSite} → {o.to} · {o.toSite}</p><p className="text-xs text-slate-500">{o.items.length} device(s)</p></button>)}{!incoming.length&&<Notice>No incoming STOs for this role and site.</Notice>}</div>}
            {step===1 && <div className="max-w-xl space-y-3"><div className={card}><b>{receiveId}</b><p className="text-sm text-slate-500">{selectedOrder?.items.length} devices awaiting receipt</p></div><Label>Receipt method</Label>{['Single / select devices','Bulk receipt'].map(x=><button key={x} onClick={()=>setReceiveMode(x)} className={`block w-full rounded-xl border p-4 text-left ${receiveMode===x?'border-teal-700 bg-teal-50':'border-slate-200'}`}><b>{x}</b></button>)}<button className={btn} onClick={()=>setStep(2)}>Continue</button></div>}
            {step===2 && <div className="max-w-2xl space-y-3">{(selectedOrder?.items||[]).map(d=><div key={d.imei} className={card}><b>{d.serial}</b><p className="text-xs text-slate-500">IMEI {d.imei} · Dispatch condition: {d.condition}</p><Label>Physical condition at receipt</Label><select className={field} value={receiptConditions[d.imei]||d.condition} onChange={e=>setReceiptConditions(v=>({...v,[d.imei]:e.target.value}))}>{conditions.map(c=><option key={c}>{c}</option>)}</select>{(receiptConditions[d.imei]||d.condition)!==d.condition&&<p className="mt-2 flex items-center gap-2 text-xs text-amber-700"><AlertTriangle size={14}/> Condition mismatch. Add a receipt note in the live system.</p>}</div>)}<button className={btn} onClick={()=>setStep(3)}>Review receipt</button></div>}
            {step===3 && <div className="max-w-xl space-y-3"><div className={card}><b>Confirm {receiveId}</b>{(selectedOrder?.items||[]).map(d=><p key={d.imei} className="mt-2 border-t pt-2 text-sm">{d.serial} · {d.condition} → {receiptConditions[d.imei]||d.condition}</p>)}</div><Notice>No approval step. Receipt updates the destination stock bucket.</Notice><button className={btn} onClick={confirmReceipt}>Confirm receipt</button></div>}
          </>}
        </>}
        {page==='Requests' && <div className="max-w-xl space-y-3">{role!=='Custodian'?<Notice error>Only Custodians can create IT device requests.</Notice>:<><h3 className="font-bold">Request devices from Site IT</h3><div><Label>Quantity</Label><input className={field} type="number" min="1" value={request.qty} onChange={e=>setRequest(v=>({...v,qty:e.target.value}))}/></div><div><Label>Reason</Label><textarea className={field} value={request.reason} onChange={e=>setRequest(v=>({...v,reason:e.target.value}))}/></div><button className={btn} onClick={()=>{setRequests(v=>[{id:'REQ-'+String(v.length+1).padStart(3,'0'),site,qty:Number(request.qty),reason:request.reason,status:'Pending Site IT'},...v]);setNotice('Request submitted to Site IT.');}}>Submit request</button></>}{requests.map(r=><div key={r.id} className={card}><b>{r.id}</b><p className="text-sm">{r.site} · {r.qty} device(s) · {r.status}</p><p className="text-xs text-slate-500">{r.reason}</p></div>)}</div>}
        {page==='Inventory Register' && <div className="space-y-3"><div className="grid gap-3 sm:grid-cols-3"><div className={card}><p className="text-xs text-slate-500">Total devices</p><b className="text-2xl">{inventory.filter(d=>role==='Administrator'||d.owner===role).length}</b></div><div className={card}><p className="text-xs text-slate-500">Available</p><b className="text-2xl">{inventory.filter(d=>(role==='Administrator'||d.owner===role)&&d.status==='Available').length}</b></div><div className={card}><p className="text-xs text-slate-500">In transit</p><b className="text-2xl">{inventory.filter(d=>(role==='Administrator'||d.owner===role)&&d.status==='In Transit').length}</b></div></div><div className="overflow-x-auto rounded-xl border"><table className="w-full min-w-[700px] text-left text-sm"><thead className="bg-slate-50 text-xs uppercase text-slate-500"><tr>{['IMEI','Serial','Product','Owner','Site','Condition','Status'].map(x=><th key={x} className="p-3">{x}</th>)}</tr></thead><tbody>{inventory.filter(d=>role==='Administrator'||d.owner===role).map(d=><tr key={d.imei} className="border-t"><td className="p-3 font-mono text-xs">{d.imei}</td><td className="p-3">{d.serial}</td><td className="p-3">{d.product}</td><td className="p-3">{d.owner}</td><td className="p-3">{d.site}</td><td className="p-3">{d.condition}</td><td className="p-3">{d.status}</td></tr>)}</tbody></table></div><h3 className="font-bold">STO register</h3>{orders.map(o=><div key={o.id} className="flex flex-wrap items-center justify-between gap-2 rounded-lg border p-3 text-sm"><div><b>{o.id}</b><p className="text-xs text-slate-500">{o.from} · {o.fromSite} → {o.to} · {o.toSite} · {o.items.length} devices</p></div><span className="rounded-full bg-slate-100 px-2 py-1 text-xs">{o.status}</span></div>)}</div>}
      </main>
      <div className="mt-4 flex flex-wrap items-center gap-2 text-xs text-slate-500"><CheckCircle2 size={15} className="text-teal-700"/>{notice}</div>
      <p className="mt-4 text-xs text-slate-400">This is a preview model using local sample data. Authentication, Supabase persistence, barcode validation, XLSX parsing and server-side role enforcement are not connected.</p>
    </div>
  </div>;
}
