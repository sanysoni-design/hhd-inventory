import { useEffect, useMemo, useState } from 'react';
import { Download, FileUp, Plus, ScanLine, Trash2, Package, ArrowLeft, CheckCircle2, AlertTriangle, RefreshCw } from 'lucide-react';
import { operationsApi } from './operationsApi.js';

const PHYSICAL_CONDITIONS = ['good', 'damaged'];
const FUNCTIONAL_CONDITIONS = ['working', 'not_working'];
const human = (v) => String(v || '').replaceAll('_',' ').replace(/\b\w/g,m=>m.toUpperCase());
const csvParse = (text) => {
  const rows=[]; let row=[],cell='',quoted=false;
  const input=String(text||'').replace(/^\uFEFF/,'');
  for(let i=0;i<input.length;i++){const c=input[i];if(quoted){if(c==='"'&&input[i+1]==='"'){cell+='"';i++;}else if(c==='"')quoted=false;else cell+=c;}else if(c==='"')quoted=true;else if(c===','){row.push(cell.trim());cell='';}else if(c==='\n'||c==='\r'){if(c==='\r'&&input[i+1]==='\n')i++;row.push(cell.trim());if(row.some(Boolean))rows.push(row);row=[];cell='';}else cell+=c;}
  if(cell||row.length){row.push(cell.trim());if(row.some(Boolean))rows.push(row);} return rows;
};
const downloadCsv=(name,rows)=>{const csv=rows.map(r=>r.map(v=>{const s=String(v??'');return /[",\n]/.test(s)?'"'+s.replace(/"/g,'""')+'"':s;}).join(',')).join('\r\n');const url=URL.createObjectURL(new Blob(['\uFEFF'+csv],{type:'text/csv;charset=utf-8'}));const a=document.createElement('a');a.href=url;a.download=name;a.click();URL.revokeObjectURL(url);};
const cls={btn:'ol-button ol-button-primary',secondary:'ol-button ol-button-secondary',field:'ol-field',input:'ol-input'};
function Stepper({steps,step}){return <div className="ol-sto-steps">{steps.map((s,i)=><div key={s} className={i===step?'active':i<step?'done':''}><b>{i<step?'✓':i+1}</b><span>{s}</span></div>)}</div>;}
function Card({title,subtitle,children}){return <section className="ol-panel"><header className="ol-panel-head"><div><h3>{title}</h3>{subtitle&&<p>{subtitle}</p>}</div></header>{children}</section>;}
function Field({label,children}){return <label className="ol-field"><span>{label}</span>{children}</label>;}
function Notice({children,error=false}){return children?<div className={`ol-form-note ${error?'ol-banner-error':''}`}>{children}</div>:null;}
function Select({value,onChange,children,required=false}){return <select value={value} onChange={e=>onChange(e.target.value)} required={required}>{children}</select>;}

export default function StockControlWorkspace({site,sites=[],roleAssignments=[],can=()=>false,flash=()=>{},onRefresh=()=>{}}){
 const [view,setView]=useState('home'),[step,setStep]=useState(0),[busy,setBusy]=useState(false);
 const [products,setProducts]=useState([]),[inventory,setInventory]=useState([]),[orders,setOrders]=useState([]),[requests,setRequests]=useState([]),[lastCreatedProduct,setLastCreatedProduct]=useState(null);
 const [owner,setOwner]=useState('it'),[entryMode,setEntryMode]=useState('scan'),[batch,setBatch]=useState([]);
 const [scan,setScan]=useState({imei:'',serial:'',product_id:'',physical_condition:'good',functional_condition:'working'});
 const [product,setProduct]=useState({product_name:'',product_type:'HHD',product_category:'Handheld Device',model:'',brand:'',brand_cost:''});
 const [source,setSource]=useState('it'),[toDepartment,setToDepartment]=useState('operations'),[toSite,setToSite]=useState(site),[stoMode,setStoMode]=useState('scan'),[stoBatch,setStoBatch]=useState([]),[stoScan,setStoScan]=useState({scan_value:''}),[bulkErrors,setBulkErrors]=useState([]),[bulkText,setBulkText]=useState('');
 const [selectedSto,setSelectedSto]=useState(''),[receiveMode,setReceiveMode]=useState('selected'),[receiveSelection,setReceiveSelection]=useState([]),[receiptNotes,setReceiptNotes]=useState('');
 const [requestQty,setRequestQty]=useState('1'),[requestReason,setRequestReason]=useState('');
 const assigned=roleAssignments.filter(r=>r.site_code==='*'||r.site_code===site).map(r=>r.role_code);
 const isAdmin=assigned.includes('admin'),isSiteIT=assigned.includes('site_it'),isAsset=assigned.includes('operations_spoc'),isCustodian=assigned.includes('assigned_employee');
 const canProduct=can('inventory','manage_products'),canAdd=can('inventory','add'),canCreate=can('sto','create')&&can('sto','dispatch'),canReceive=can('sto','receive'),canRequest=can('sto','request');
 const owners=isAdmin?['it','operations']:[...(isSiteIT?['it']:[]),...(isAsset?['operations']:[])];
 const currentProduct=products.find(p=>p.id===scan.product_id);
 const available=inventory.filter(d=>d.owner_department===source&&d.stock_state==='available'&&d.site_code===site);
 const openIncoming=orders.filter(o=>o.to_site_code===site&&['dispatched','partially_received'].includes(o.status)&&((o.to_department==='it'&&(isSiteIT||isAdmin))||(o.to_department==='operations'&&(isAsset||isCustodian||isAdmin))));
 const activeOrder=orders.find(o=>o.id===selectedSto);
 const lines=activeOrder?.lines||[];
 const selectedLines=lines.filter(l=>receiveSelection.includes(l.device_serial));
 const reset=()=>{setStep(0);setBatch([]);setStoBatch([]);setReceiveSelection([]);setBulkErrors([]);};
 const load=async()=>{
   if(!site)return;setBusy(true);
   try{
     const [p,inventorySets,sto,req]=await Promise.all([
       canProduct||can('inventory','view')?operationsApi.listProductMaster(site):Promise.resolve([]),
       Promise.all(owners.map(department=>operationsApi.listInventory(site,department))),
       can('sto','view')||can('sto','create')||can('sto','receive')?operationsApi.listSto(site,150):Promise.resolve([]),
       (isSiteIT||isAdmin||isCustodian)?operationsApi.listDeviceRequests(site):Promise.resolve([]),
     ]);
     setProducts(Array.isArray(p)?p:[]);setInventory(inventorySets.flatMap(rows=>Array.isArray(rows)?rows:[]));
     setOrders(Array.isArray(sto)?sto:[]);setRequests(Array.isArray(req)?req:[]);
   }catch(e){flash(e.message||'Unable to load inventory and STO data.','error');}
   finally{setBusy(false);}
 };
 useEffect(()=>{load();},[site,roleAssignments.map(r=>r.role_code+':'+r.site_code).join('|')]);
 const go=(next)=>{reset();setView(next);};
 const addInventoryScan=()=>{
   const key=scan.imei.trim()||scan.serial.trim();if(!key)return flash('Scan or enter an IMEI or serial number.','error');
   if(!scan.product_id)return flash('Select a product from the master list.','error');
   if(!PHYSICAL_CONDITIONS.includes(scan.physical_condition)||!FUNCTIONAL_CONDITIONS.includes(scan.functional_condition))return flash('Select both physical and functional conditions.','error');
   if(batch.some(x=>(scan.imei&&x.imei===scan.imei)||(scan.serial&&x.serial===scan.serial)))return flash('Duplicate device in this batch.','error');
   setBatch(v=>[...v,{...scan,imei:scan.imei.trim(),serial:scan.serial.trim()}]);setScan(v=>({...v,imei:'',serial:''}));
 };
 const validateInventoryFile=async file=>{
   const rows=csvParse(await file.text()),errs=[],items=[];
   rows.slice(1).forEach((r,i)=>{if(r.length<5)errs.push(`Row ${i+2}: expected IMEI, Serial, Product ID, Physical Condition, Functional Condition.`);
    else if(!r[0]&&!r[1])errs.push(`Row ${i+2}: IMEI or serial is required.`);
    else if(!products.some(p=>p.id===r[2]))errs.push(`Row ${i+2}: Product ID not found: ${r[2]}.`);
    else if(!PHYSICAL_CONDITIONS.includes(r[3].toLowerCase()))errs.push(`Row ${i+2}: Physical Condition must be Good or Bad.`);
    else if(!FUNCTIONAL_CONDITIONS.includes(r[4].toLowerCase().replaceAll(' ', '_')))errs.push(`Row ${i+2}: Functional Condition must be Working or Non Working.`);
    else items.push({imei:r[0],serial:r[1],product_id:r[2],physical_condition:r[3].toLowerCase()==='bad'?'damaged':'good',functional_condition:r[4].toLowerCase().replaceAll(' ','_')});});
   setBulkErrors(errs);setBatch(items);if(!errs.length&&items.length)setStep(3);
 };
 const submitInventory=async()=>{
   setBusy(true);try{const result=await operationsApi.addInventory(site,owner,batch);flash(`${result.added_count} devices added to ${human(owner)} inventory.`);setBatch([]);setView('register');await load();}catch(e){flash(e.message||'Inventory batch could not be saved.','error');}finally{setBusy(false);}
 };
 const createProduct=async()=>{
   setBusy(true);try{const p=await operationsApi.createProduct(site,product);setLastCreatedProduct(p);flash(`${p.product_name} created successfully. Product ID: ${p.id}`);setProduct({product_name:'',product_type:'HHD',product_category:'Handheld Device',model:'',brand:'',brand_cost:''});setStep(0);await load();}catch(e){flash(e.message||'Product could not be created.','error');}finally{setBusy(false);}
 };
 const addStoDevice=()=>{
   const scanValue=stoScan.scan_value.trim();
   if(!scanValue)return flash('Scan an IMEI or serial number.','error');
   if(stoBatch.some(x=>x.scan_value.toLowerCase()===scanValue.toLowerCase()))return flash('Device already in STO batch.','error');
   const sourceDevice=inventory.find(d=>d.site_code===site&&d.owner_department===source&&(String(d.serial||'').toLowerCase()===scanValue.toLowerCase()||String(d.imei||'').toLowerCase()===scanValue.toLowerCase()));
   if(!sourceDevice)return flash('Device not found in the selected source inventory.','error');
   if(!sourceDevice.product_id)return flash('This device has no Product ID mapped in the source inventory. Correct the product mapping before creating the STO.','error');
   setStoBatch(v=>[...v,{scan_value:scanValue,product_id:sourceDevice.product_id,product_name:sourceDevice.product_name}]);setStoScan({scan_value:''});
 };
 const validateStoFile=async file=>{
   const rows=csvParse(await file.text()),errs=[],items=[];
   rows.slice(1).forEach((r,i)=>{
    const row=i+2,scanValue=r[1]||r[0],productId=(r[2]||'').trim();
    if(r.length<3)errs.push(`Row ${row}: expected IMEI, Serial, Product ID.`);
    else if(!r[0]&&!r[1])errs.push(`Row ${row}: IMEI or serial is required.`);
    else if(!productId)errs.push(`Row ${row}: Product ID is required.`);
    
    else {
      const sourceDevice=inventory.find(d=>d.site_code===site&&d.owner_department===source&&(String(d.serial||'').toLowerCase()===String(scanValue).toLowerCase()||String(d.imei||'').toLowerCase()===String(scanValue).toLowerCase()));
      if(!sourceDevice)errs.push(`Row ${row}: device ${scanValue} is not present in the selected source inventory.`);
      else if(!sourceDevice.product_id)errs.push(`Row ${row}: source device ${scanValue} has no Product ID mapped.`);
      else if(String(sourceDevice.product_id).toLowerCase()!==productId.toLowerCase())errs.push(`Row ${row}: Product ID does not match the source inventory record for ${scanValue}. Expected ${sourceDevice.product_id}.`);
      else items.push({scan_value:scanValue,product_id:sourceDevice.product_id});
    }
   });
   setBulkErrors(errs);setStoBatch(items);if(!errs.length&&items.length)setStep(4);
 };
 const submitSto=async()=>{
   setBusy(true);try{const result=await operationsApi.createStoTransfer(site,toSite,source,toDepartment,stoBatch, 'Created through guided STO workflow');flash(`${result.sto_number} dispatched with ${result.device_count} device(s). No approval required.`);setStoBatch([]);setView('register');await load();}catch(e){flash(e.message||'STO could not be created.','error');}finally{setBusy(false);}
 };
 const receive=async()=>{
   if(!selectedLines.length)return flash('Select at least one device to receive.','error');
   const payload=selectedLines.map(l=>({scan_value:l.device_serial}));
   setBusy(true);try{const result=await operationsApi.receiveStoDevices(selectedSto,payload,receiptNotes);flash(`${result.received_count} device(s) received against ${result.sto_number}. ${result.remaining_devices} remaining.`);setStep(0);setSelectedSto('');setReceiveSelection([]);await load();}catch(e){flash(e.message||'STO receipt failed.','error');}finally{setBusy(false);}
 };
 const createRequest=async()=>{
   setBusy(true);try{const result=await operationsApi.createDeviceRequest(site,Number(requestQty),requestReason);flash(`Request ${result.request_number} submitted to Site IT.`);setRequestReason('');setRequestQty('1');await load();}catch(e){flash(e.message||'Request could not be submitted.','error');}finally{setBusy(false);}
 };
 const updateRequest=async(r,status)=>{
   setBusy(true);try{await operationsApi.updateDeviceRequest(r.id,status,'Updated by Site IT');flash(`${r.request_number} updated.`);await load();}catch(e){flash(e.message||'Request update failed.','error');}finally{setBusy(false);}
 };
 const menu=[
  ...(canProduct?[['products','Master product']]:[]),
  ...(canAdd?[['inventory','Add / update inventory']]:[]),
  ...(canCreate?[['sto','Create STO']]:[]),
  ...(canReceive?[['receive','Receive STO']]:[]),
  ...(canRequest||isSiteIT||isAdmin?[['requests','IT device requests']]:[]),
  ...(can('inventory','view')?[['register','Inventory & STO register']]:[]),
 ];
 return <div className="ol-stock-control">
  <div className="ol-stock-head"><div><span className="ol-eyebrow">INVENTORY OPERATIONS</span><h2>Inventory & Stock Transfer</h2><p>{site} · Live Supabase data · Guided workflows</p></div><button className="ol-button ol-button-secondary" onClick={load} disabled={busy}><RefreshCw size={15}/> Refresh</button></div>
  <div className="ol-stock-menu">{menu.map(([id,label])=><button key={id} className={view===id?'active':''} onClick={()=>go(id)}>{label}</button>)}</div>
  {busy&&<div className="ol-loading"><span/></div>}
  {view==='home'&&<div className="ol-metric-grid"><div className="ol-metric"><Package/><span>Products</span><strong>{products.length}</strong><small>Active product master records</small></div><div className="ol-metric"><Package/><span>Visible devices</span><strong>{inventory.length}</strong><small>Both inventory departments</small></div><div className="ol-metric"><ScanLine/><span>Open STOs</span><strong>{orders.filter(o=>['dispatched','partially_received'].includes(o.status)).length}</strong><small>Awaiting receipt</small></div><div className="ol-metric"><FileUp/><span>Open requests</span><strong>{requests.filter(r=>r.status==='open'||r.status==='in_progress').length}</strong><small>Custodian IT requests</small></div></div>}
  {view==='products'&&<Card title="Product master" subtitle="Create a product once; select it while registering each device.">
   {!canProduct?<Notice error>Product master access is not enabled for your role.</Notice>:<><Stepper steps={['Product details','Specifications','Review']} step={step}/>
    {step===0&&<div className="ol-form-grid"><Field label="Product name *"><input value={product.product_name} onChange={e=>setProduct(v=>({...v,product_name:e.target.value}))} required/></Field><Field label="Product type *"><select value={product.product_type} onChange={e=>setProduct(v=>({...v,product_type:e.target.value}))}><option>HHD</option><option>Scanner</option><option>Mobile Device</option><option>Other IT Device</option></select></Field><div className="ol-form-actions"><button className={cls.btn} disabled={!product.product_name.trim()} onClick={()=>{if(products.some(p=>p.product_name.toLowerCase()===product.product_name.trim().toLowerCase()))return flash('Duplicate product name exists.','error');setStep(1);}}>Continue</button></div></div>}
    {step===1&&<div className="ol-form-grid"><Field label="Product category *"><input value={product.product_category} onChange={e=>setProduct(v=>({...v,product_category:e.target.value}))}/></Field><Field label="Brand *"><input value={product.brand} onChange={e=>setProduct(v=>({...v,brand:e.target.value}))}/></Field><Field label="Model *"><input value={product.model} onChange={e=>setProduct(v=>({...v,model:e.target.value}))}/></Field><Field label="Brand cost (₹) *"><input type="number" min="0" value={product.brand_cost} onChange={e=>setProduct(v=>({...v,brand_cost:e.target.value}))}/></Field><div className="ol-form-actions"><button className={cls.secondary} onClick={()=>setStep(0)}>Back</button><button className={cls.btn} disabled={!product.brand.trim()||!product.model.trim()||product.brand_cost===''||Number(product.brand_cost)<0} onClick={()=>{if(products.some(p=>p.brand.toLowerCase()===product.brand.trim().toLowerCase()&&p.model.toLowerCase()===product.model.trim().toLowerCase()))return flash('Duplicate brand + model already exists.','error');setStep(2);}}>Review</button></div></div>}
    {step===2&&<div className="ol-review-card">{Object.entries(product).map(([k,v])=><div key={k}><span>{human(k)}</span><b>{k==='brand_cost'?'₹'+v:v}</b></div>)}<div className="ol-form-actions"><button className={cls.secondary} onClick={()=>setStep(1)}>Back</button><button className={cls.btn} onClick={createProduct} disabled={busy}>Create product</button></div></div>}</>}
   {lastCreatedProduct&&<div className="ol-form-note"><strong>Product created:</strong> {lastCreatedProduct.product_name} · <strong>Product ID:</strong> <code className="ol-mono">{lastCreatedProduct.id}</code><span> — Use this exact ID in the Product ID column of the bulk inventory upload.</span></div>}
   <div className="ol-simple-table"><table><thead><tr><th>Product ID</th><th>Product</th><th>Type / Category</th><th>Brand / Model</th><th>Brand cost</th></tr></thead><tbody>{products.map(p=><tr key={p.id}><td className="ol-mono">{p.id}</td><td>{p.product_name}</td><td>{p.product_type} · {p.product_category}</td><td>{p.brand} · {p.model}</td><td>₹{Number(p.brand_cost||0).toLocaleString('en-IN')}</td></tr>)}</tbody></table></div>
  </Card>}
  {view==='inventory'&&<Card title="Add / update inventory" subtitle="Choose the inventory owner first. Each scan adds a device to the batch; submit only after review.">
   {!canAdd?<Notice error>Inventory addition is not enabled for your role.</Notice>:<><Stepper steps={['Owner','Method','Add devices','Review']} step={step}/>
    {step===0&&<div className="ol-form-grid">{owners.map(o=><button key={o} className={owner===o?cls.btn:cls.secondary} onClick={()=>setOwner(o)}>{human(o)} inventory</button>)}<div className="ol-form-actions"><button className={cls.btn} disabled={!owners.length} onClick={()=>setStep(1)}>Continue</button></div></div>}
    {step===1&&<div className="ol-form-grid">{[['scan','Single / multi-device scan'],['bulk','Bulk spreadsheet upload']].map(([v,l])=><button key={v} className={entryMode===v?cls.btn:cls.secondary} onClick={()=>setEntryMode(v)}>{l}</button>)}<div className="ol-form-actions"><button className={cls.secondary} onClick={()=>setStep(0)}>Back</button><button className={cls.btn} onClick={()=>setStep(2)}>Continue</button></div></div>}
    {step===2&&entryMode==='scan'&&<><div className="ol-form-grid"><Field label="IMEI / barcode"><input value={scan.imei} onChange={e=>setScan(v=>({...v,imei:e.target.value}))} placeholder="Scan IMEI (optional if serial entered)"/></Field><Field label="Serial number"><input value={scan.serial} onChange={e=>setScan(v=>({...v,serial:e.target.value}))} placeholder="Scan serial (optional if IMEI entered)"/></Field><Field label="Product master *"><Select value={scan.product_id} onChange={v=>setScan(x=>({...x,product_id:v}))}><option value="">Select product</option>{products.map(p=><option key={p.id} value={p.id}>{p.product_name} · {p.brand} {p.model}</option>)}</Select></Field><Field label="Physical condition *"><Select value={scan.physical_condition} onChange={v=>setScan(x=>({...x,physical_condition:v}))}><option value="good">Good</option><option value="damaged">Bad</option></Select></Field><Field label="Functional condition *"><Select value={scan.functional_condition} onChange={v=>setScan(x=>({...x,functional_condition:v}))}><option value="working">Working</option><option value="not_working">Non Working</option></Select></Field><div className="ol-form-actions"><button className={cls.btn} onClick={addInventoryScan}><Plus size={15}/> Add device to batch</button></div></div><div className="ol-sto-scan-list"><div className="ol-sto-scan-heading"><b>Batch · {batch.length} device(s)</b></div>{batch.map((d,i)=><div className="ol-sto-scan-item" key={i}><span>{d.serial||d.imei} · {products.find(p=>p.id===d.product_id)?.product_name} · {human(d.physical_condition)} / {human(d.functional_condition)}</span><button onClick={()=>setBatch(v=>v.filter((_,j)=>j!==i))}><Trash2 size={14}/></button></div>)}</div><button className={cls.btn} disabled={!batch.length} onClick={()=>setStep(3)}>Review batch</button></>}
    {step===2&&entryMode==='bulk'&&<div className="ol-form-grid"><button className={cls.secondary} onClick={()=>downloadCsv('HHD-Inventory-Template.csv',[['IMEI','Serial','Product ID','Physical Condition'],['356789012345671','TC21-001',products[0]?.id||'','good']])}><Download size={15}/> Download Excel-compatible CSV template</button><Field label="Upload completed template (.csv)"><input type="file" accept=".csv,text/csv" onChange={e=>e.target.files?.[0]&&validateInventoryFile(e.target.files[0])}/></Field>{bulkErrors.map((e,i)=><Notice key={i} error>{e}</Notice>)}{batch.length>0&&<Notice>{batch.length} rows validated successfully.</Notice>}<button className={cls.secondary} onClick={()=>setStep(1)}>Back</button></div>}
    {step===3&&<><div className="ol-review-card"><b>{batch.length} devices · {human(owner)} inventory · {site}</b>{batch.map((d,i)=><div key={i}><span>{d.serial||'Auto serial'} · {d.imei||'No IMEI'}</span><b>{human(d.physical_condition)} / {human(d.functional_condition)}</b></div>)}</div><div className="ol-form-actions"><button className={cls.secondary} onClick={()=>setStep(2)}>Back</button><button className={cls.btn} disabled={busy||!batch.length} onClick={submitInventory}>Submit inventory batch</button></div></>}
   </>}
  </Card>}
  {view==='sto'&&<Card title="Create Stock Transfer Order" subtitle="Select the route, then scan, select or upload the devices. STO dispatch is immediate; no approval step.">
   {!canCreate?<Notice error>STO creation and dispatch are not enabled for your role.</Notice>:<><Stepper steps={['Source','Destination','Method','Devices','Review']} step={step}/>
    {step===0&&<div className="ol-form-grid">{owners.map(o=><button key={o} className={source===o?cls.btn:cls.secondary} onClick={()=>{setSource(o);setToDepartment(o==='operations'?'it':'operations');setToSite(site);setStoBatch([]);}}>{human(o)} source stock</button>)}<div className="ol-form-actions"><button className={cls.btn} onClick={()=>setStep(1)}>Continue</button></div></div>}
    {step===1&&<div className="ol-form-grid"><Field label="Destination department"><Select value={toDepartment} onChange={v=>{setToDepartment(v);setToSite(v==='operations'?site:(sites.find(s=>s!==site)||site));}}><option value="it">Site IT</option><option value="operations">Operations</option></Select></Field><Field label="Destination site">{(source==='operations'&&toDepartment==='it')||(source==='it'&&toDepartment==='operations')?<input value={site} disabled/>:<Select value={toSite} onChange={setToSite}><option value="">Select destination site</option>{sites.filter(s=>s!==site).map(s=><option key={s} value={s}>{s}</option>)}</Select>}</Field><Notice error={(source==='it'&&toDepartment==='it'&&toSite===site)||(source==='it'&&toDepartment==='operations'&&toSite!==site)||(source==='operations'&&(toDepartment!=='it'||toSite!==site))}>Invalid route. Site IT → Site IT must be inter-site. Site IT → Operations and Operations → Site IT must remain within the same site.</Notice><div className="ol-form-actions"><button className={cls.secondary} onClick={()=>setStep(0)}>Back</button><button className={cls.btn} disabled={!toSite||(source==='it'&&toDepartment==='it'&&toSite===site)||(source==='it'&&toDepartment==='operations'&&toSite!==site)||(source==='operations'&&(toDepartment!=='it'||toSite!==site))} onClick={()=>setStep(2)}>Continue</button></div></div>}
    {step===2&&<div className="ol-form-grid">{[['scan','Single / multi-device scan'],['select','Select from inventory'],['bulk','Bulk spreadsheet upload']].map(([v,l])=><button key={v} className={stoMode===v?cls.btn:cls.secondary} onClick={()=>setStoMode(v)}>{l}</button>)}<div className="ol-form-actions"><button className={cls.secondary} onClick={()=>setStep(1)}>Back</button><button className={cls.btn} onClick={()=>setStep(3)}>Continue</button></div></div>}
    {step===3&&stoMode==='scan'&&<><div className="ol-form-grid"><Field label="IMEI / serial scan"><input value={stoScan.scan_value} onChange={e=>setStoScan(v=>({...v,scan_value:e.target.value}))} placeholder="Scan either identifier"/></Field><div className="ol-form-actions"><button className={cls.btn} onClick={addStoDevice}><Plus size={15}/> Add to STO</button></div></div><div className="ol-sto-scan-list"><b>STO batch · {stoBatch.length}</b>{stoBatch.map((d,i)=><div className="ol-sto-scan-item" key={i}><span>{d.scan_value}</span><button onClick={()=>setStoBatch(v=>v.filter((_,j)=>j!==i))}><Trash2 size={14}/></button></div>)}</div><button className={cls.btn} disabled={!stoBatch.length} onClick={()=>setStep(4)}>Review devices</button></>}
    {step===3&&stoMode==='select'&&<><div className="ol-sto-scan-list">{available.map(d=><label className="ol-stock-check" key={d.serial}><input type="checkbox" checked={stoBatch.some(x=>x.scan_value===d.serial)} onChange={e=>setStoBatch(v=>e.target.checked?[...v,{scan_value:d.serial}]:v.filter(x=>x.scan_value!==d.serial))}/><span><b>{d.serial}</b><small>{d.imei||'—'} · {d.product_name||d.make+' '+d.model} · {human(d.physical_condition)}</small></span></label>)}{!available.length&&<Notice>No available devices in the selected source inventory.</Notice>}</div><button className={cls.btn} disabled={!stoBatch.length} onClick={()=>setStep(4)}>Review {stoBatch.length} selected</button></>}
    {step===3&&stoMode==='bulk'&&<div className="ol-form-grid"><button className={cls.secondary} onClick={()=>downloadCsv('HHD-STO-Template.csv',[['IMEI','Serial','Product ID','Physical Condition'],['356789012345671','TC21-001',inventory.find(d=>d.owner_department===source&&d.site_code===site)?.product_id||'','good']])}><Download size={15}/> Download Excel-compatible CSV template</button><Field label="Upload completed template (.csv)"><input type="file" accept=".csv,text/csv" onChange={e=>e.target.files?.[0]&&validateStoFile(e.target.files[0])}/></Field>{bulkErrors.map((e,i)=><Notice key={i} error>{e}</Notice>)}<button className={cls.secondary} onClick={()=>setStep(2)}>Back</button></div>}
    {step===4&&<><div className="ol-review-card"><b>{human(source)} · {site} → {human(toDepartment)} · {toSite}</b>{stoBatch.map((d,i)=><div key={i}><span>{d.scan_value} · Product ID: {d.product_id||'—'}</span><b>{d.scan_value}</b></div>)}</div><div className="ol-form-actions"><button className={cls.secondary} onClick={()=>setStep(3)}>Back</button><button className={cls.btn} disabled={busy||!stoBatch.length} onClick={submitSto}>Create and dispatch STO</button></div></>}
   </>}
  </Card>}
  {view==='requests'&&<Card title="IT device requests" subtitle="Only Custodians can submit requests. Site IT processes requests and creates the STO from its inventory.">
   {canRequest&&<div className="ol-form-grid"><Field label="Requesting site"><input value={site} disabled/></Field><Field label="Quantity"><input type="number" min="1" max="100" value={requestQty} onChange={e=>setRequestQty(e.target.value)}/></Field><Field label="Reason"><textarea value={requestReason} onChange={e=>setRequestReason(e.target.value)} required/></Field><button className={cls.btn} disabled={busy||!requestReason.trim()||Number(requestQty)<1} onClick={createRequest}>Submit request to Site IT</button></div>}
   {(isSiteIT||isAdmin)&&requests.map(r=><div className="ol-sto-scan-item" key={r.id}><span><b>{r.request_number}</b> · {r.site_code} · Qty {r.quantity}<small>{r.reason} · {r.status}</small></span>{r.status==='open'&&<button onClick={()=>updateRequest(r,'in_progress')}>Start</button>}{r.status==='in_progress'&&<button onClick={()=>updateRequest(r,'fulfilled')}>Mark fulfilled</button>}</div>)}
   {isCustodian&&requests.filter(r=>r.requested_by===undefined||r.requested_by).map(r=><div className="ol-sto-scan-item" key={r.id}><span>{r.request_number} · Qty {r.quantity}<small>{r.status} · {r.reason}</small></span></div>)}
  </Card>}
  {view==='register'&&<><Card title="Inventory register" subtitle="Live device positions for the selected site."><div className="ol-simple-table"><table><thead><tr><th>IMEI</th><th>Serial</th><th>Product</th><th>Owner</th><th>Condition</th><th>State</th></tr></thead><tbody>{inventory.map(d=><tr key={d.serial}><td className="ol-mono">{d.imei||'—'}</td><td className="ol-mono">{d.serial}</td><td>{d.product_name||d.make+' '+d.model}</td><td>{human(d.owner_department)}</td><td>{human(d.physical_condition)}</td><td>{human(d.stock_state)}</td></tr>)}</tbody></table></div></Card><Card title="STO register" subtitle="Dispatch, partial receipt and full receipt history."><div className="ol-simple-table"><table><thead><tr><th>STO</th><th>From</th><th>To</th><th>Status</th><th>Devices</th><th>Received</th></tr></thead><tbody>{orders.map(o=><tr key={o.id}><td>{o.sto_number}</td><td>{o.from_site_code} · {human(o.from_department)}</td><td>{o.to_site_code} · {human(o.to_department)}</td><td>{human(o.status)}</td><td>{o.device_count}</td><td>{o.received_count}</td></tr>)}</tbody></table></div></Card></>}
  {view==='receive'&&<Card title="Receive STO" subtitle="Select a dispatched STO for your destination site. No approval is required.">
   {!canReceive?<Notice error>STO receipt permission is not enabled for your role.</Notice>:step===0?<div className="ol-form-grid"><Field label="Incoming STO"><Select value={selectedSto} onChange={v=>{setSelectedSto(v);const o=orders.find(x=>x.id===v);setReceiveSelection((o?.lines||[]).filter(l=>l.status==='dispatched').map(l=>l.device_serial));setReceiptConditions({});}}><option value="">Select incoming STO</option>{openIncoming.map(o=><option key={o.id} value={o.id}>{o.sto_number} · {o.device_count} devices · {human(o.to_department)}</option>)}</Select></Field><button className={cls.btn} disabled={!selectedSto} onClick={()=>setStep(1)}>Continue</button></div>:step===1?<><Stepper steps={['Select STO','Select devices','Condition','Confirm']} step={1}/><div className="ol-form-grid"><Field label="Receipt mode"><Select value={receiveMode} onChange={v=>{setReceiveMode(v);if(v==='all')setReceiveSelection(lines.filter(l=>l.status==='dispatched').map(l=>l.device_serial));}}><option value="selected">Select individual devices</option><option value="all">Receive all pending devices (bulk)</option></Select></Field><div className="ol-sto-scan-list">{lines.filter(l=>l.status==='dispatched').map(l=><label className="ol-stock-check" key={l.device_serial}><input type="checkbox" checked={receiveMode==='all'||receiveSelection.includes(l.device_serial)} disabled={receiveMode==='all'} onChange={e=>setReceiveSelection(v=>e.target.checked?[...v,l.device_serial]:v.filter(x=>x!==l.device_serial))}/><span><b>{l.device_serial}</b><small>{l.imei_number||'—'} · Dispatch condition: {human(l.dispatch_physical_condition)}</small></span></label>)}</div><div className="ol-form-actions"><button className={cls.secondary} onClick={()=>setStep(0)}>Back</button><button className={cls.btn} disabled={!((receiveMode==='all'?lines.filter(l=>l.status==='dispatched'):selectedLines).length)} onClick={()=>setStep(2)}>Continue</button></div></div></>:step===2?<><Stepper steps={['Select STO','Select devices','Condition','Confirm']} step={2}/><div className="ol-form-grid">{(receiveMode==='all'?lines.filter(l=>l.status==='dispatched'):selectedLines).map(l=><Field key={l.device_serial} label={l.device_serial+' · Receipt physical condition'}><Select value={receiptConditions[l.device_serial]||l.dispatch_physical_condition||'good'} onChange={v=>setReceiptConditions(x=>({...x,[l.device_serial]:v}))}>{CONDITIONS.map(c=><option key={c} value={c}>{human(c)}</option>)}</Select></Field>)}<Field label="Receipt remarks"><textarea value={receiptNotes} onChange={e=>setReceiptNotes(e.target.value)}/></Field><div className="ol-form-actions"><button className={cls.secondary} onClick={()=>setStep(1)}>Back</button><button className={cls.btn} onClick={()=>setStep(3)}>Review receipt</button></div></div></>:step===3?<><Stepper steps={['Select STO','Select devices','Condition','Confirm']} step={3}/><div className="ol-review-card"><b>{activeOrder?.sto_number}</b>{(receiveMode==='all'?lines.filter(l=>l.status==='dispatched'):selectedLines).map(l=><div key={l.device_serial}><span>{l.device_serial} · {human(l.dispatch_physical_condition)} → {human(receiptConditions[l.device_serial]||l.dispatch_physical_condition)}</span>{(receiptConditions[l.device_serial]||l.dispatch_physical_condition)!==(l.dispatch_physical_condition)&&<AlertTriangle size={15}/>}</div>)}</div><div className="ol-form-actions"><button className={cls.secondary} onClick={()=>setStep(2)}>Back</button><button className={cls.btn} disabled={busy} onClick={receive}>Confirm receipt</button></div></>:null}
  </Card>}
 </div>;
}
