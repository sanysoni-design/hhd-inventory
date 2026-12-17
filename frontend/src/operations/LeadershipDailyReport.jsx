import { useCallback, useEffect, useMemo, useState } from 'react';
import { Activity, AlertTriangle, Boxes, Download, Mail, RefreshCw, Search, Send, Smartphone, Wrench } from 'lucide-react';

const n = (v) => new Intl.NumberFormat('en-IN').format(Number(v) || 0);
const human = (v) => String(v || 'Not recorded').replaceAll('_', ' ').replace(/\\b\\w/g, (x) => x.toUpperCase());
const dateOnly = (d) => new Date(d.getTime() - d.getTimezoneOffset() * 60000).toISOString().slice(0, 10);
const cell = (v) => String(v ?? '').replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');

function downloadWorkbook(sheets, filename) {
  const xml = `<?xml version="1.0"?>
<?mso-application progid="Excel.Sheet"?>
<Workbook xmlns="urn:schemas-microsoft-com:office:spreadsheet" xmlns:ss="urn:schemas-microsoft-com:office:spreadsheet">
${sheets.map(({name, rows}) => `<Worksheet ss:Name="${cell(name).slice(0,31)}"><Table>${rows.map(row => `<Row>${row.map(value => `<Cell><Data ss:Type="String">${cell(typeof value === 'object' && value !== null ? JSON.stringify(value) : value)}</Data></Cell>`).join('')}</Row>`).join('')}</Table></Worksheet>`).join('')}
</Workbook>`;
  const blob = new Blob(['\\uFEFF', xml], { type: 'application/vnd.ms-excel;charset=utf-8' });
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a'); a.href = url; a.download = filename; a.click(); URL.revokeObjectURL(url);
}
function sheetFromObjects(name, rows) {
  const keys = [...new Set(rows.flatMap((r) => Object.keys(r || {})))];
  return { name, rows: [keys, ...rows.map((r) => keys.map((k) => r?.[k] ?? ''))] };
}
function Stat({label,value,note,icon:Icon,tone='blue'}) {
  return <div className="ldr-stat"><div className={`ldr-stat-icon ${tone}`}><Icon size={19}/></div><span>{label}</span><strong>{n(value)}</strong><small>{note}</small></div>;
}
function Bar({label,value,max,sub}) {
  return <div className="ldr-bar-row"><div className="ldr-bar-label"><b>{label}</b><strong>{n(value)}</strong></div><div className="ldr-bar-track"><i style={{width:`${max ? Math.max(0,Math.min(100,value/max*100)) : 0}%`}}/></div>{sub && <small>{sub}</small>}</div>;
}
export default function LeadershipDailyReport({site, api, canExport=true}) {
  const [reportDate,setReportDate]=useState(()=>dateOnly(new Date(Date.now()-86400000)));
  const [inventory,setInventory]=useState([]);
  const [inventoryMaster,setInventoryMaster]=useState([]);
  const [hoto,setHoto]=useState([]);
  const [condition,setCondition]=useState(null);
  const [loading,setLoading]=useState(false);
  const [error,setError]=useState('');
  const [search,setSearch]=useState('');
  const [recipients,setRecipients]=useState('');
  const [cc,setCc]=useState('');
  const [bcc,setBcc]=useState('');
  const [sendEnabled,setSendEnabled]=useState(false);
  const [sendTime,setSendTime]=useState('10:00');
  const [recipientSaving,setRecipientSaving]=useState(false);
  const [recipientStatus,setRecipientStatus]=useState('');
  const [activeTab,setActiveTab]=useState('overview');

  const load=useCallback(async()=>{
    if(!site) return;
    setLoading(true);setError('');
    try {
      const [stockRows,masterRows,txRows,conditionRows,recipientConfig]=await Promise.all([
        api.exportInventoryLedger(site),
        api.getDailyReportInventoryMaster(site),
        api.getDailyReportHotoTransactions(site,reportDate),
        api.getDailyReportConditionChanges(site,reportDate),
        api.getDailyReportRecipients(site),
      ]);
      setInventory(Array.isArray(stockRows)?stockRows:[]);
      setInventoryMaster(Array.isArray(masterRows)?masterRows:[]);
      setHoto(Array.isArray(txRows)?txRows:[]);
      setCondition(conditionRows||null);
      setRecipients((recipientConfig?.to_emails||[]).join(', '));
      setCc((recipientConfig?.cc_emails||[]).join(', '));
      setBcc((recipientConfig?.bcc_emails||[]).join(', '));
      setSendEnabled(Boolean(recipientConfig?.is_enabled));
      setSendTime(String(recipientConfig?.send_time||'10:00').slice(0,5));
    } catch(e) { setError(e.message||'Report data could not be loaded.'); }
    finally { setLoading(false); }
  },[site,api,reportDate]);
  useEffect(()=>{load();},[load]);

  const currentRows=useMemo(()=>inventoryMaster.map(r=>{const p=r.stock_position||{};return {...r,device_serial:r.device_serial||r.Serial,site_code:p.site_code||site,current_stock_status:p.stock_state||'No stock position',current_owner_department:p.owner_department||'',current_holder_employee_id:p.current_holder_employee_id||'',current_physical_condition:p.physical_condition||'',current_functional_condition:p.functional_condition||'',current_position_updated_at:p.updated_at||'',stock_state:p.stock_state||'No stock position'};}),[inventoryMaster,site]);
  const transactions=useMemo(()=>hoto.filter(r=>String(r.shift_business_date||r.shift_date||'').slice(0,10)===reportDate),[hoto,reportDate]);
  const deviceRows=useMemo(()=>{
    const map=new Map();
    currentRows.forEach(r=>map.set(r.device_serial,{serial:r.device_serial,imei:r.imei_number||'',site:r.site_code||site,currentState:r.current_stock_status||r.stock_state||'Not recorded',owner:r.current_owner_department||r.owner_department||'',holder:r.current_holder_employee_id||'',physical:r.current_physical_condition||'',functional:r.current_functional_condition||'',lastMovement:r.performed_at||r.current_position_updated_at||'',events:[]}));
    transactions.forEach(t=>{
      const row=map.get(t.device_serial)||{serial:t.device_serial,imei:'',site:t.site_code||site,currentState:'No current snapshot',owner:'',holder:'',physical:'',functional:'',lastMovement:'',events:[]};
      row.events.push(t); row.lastMovement=[row.lastMovement,t.performed_at].filter(Boolean).sort().at(-1)||'';
      map.set(t.device_serial,row);
    });
    return [...map.values()].map(r=>{const events=r.events.sort((a,b)=>new Date(a.performed_at)-new Date(b.performed_at));const latest=events.at(-1);return {...r,events,handover:events.filter(e=>e.transaction_type==='handover').length,takeover:events.filter(e=>e.transaction_type==='takeover').length,latestEventType:latest?.transaction_type||'No HOTO on date',latestEventHolder:latest?.transaction_type==='handover'?(latest.to_holder_name||latest.to_holder_employee_id||'GC/TL not recorded'):(latest?.from_holder_name||latest?.from_holder_employee_id||'Operations'),reconciliationStatus:latest?.transaction_type==='handover'?'Last recorded event: handover':latest?.transaction_type==='takeover'?'Last recorded event: takeover':'No HOTO event on selected date'};});
  },[currentRows,transactions,site]);
  const conditionDetails=condition?.details||[];
  const physicalTransitions=useMemo(()=>conditionDetails.filter(r=>r.previous_physical_condition&&r.physical_condition&&r.previous_physical_condition!==r.physical_condition),[conditionDetails]);
  const functionalTransitions=useMemo(()=>conditionDetails.filter(r=>r.previous_functional_condition&&r.functional_condition&&r.previous_functional_condition!==r.functional_condition),[conditionDetails]);
  const transitionCounts=(rows,key,detailKey)=>Object.values(rows.reduce((a,r)=>{const label=`${human(r[`previous_${key}`])} → ${human(r[key])}`;const detail=human(r[detailKey]);const k=`${label}||${detail}`;if(!a[k])a[k]={label,detail,devices:new Set(),events:0};a[k].devices.add(r.device_serial);a[k].events++;return a;},{})).map(x=>({...x,devices:x.devices.size}));
  const physicalCounts=transitionCounts(physicalTransitions,'physical_condition','physical_condition_detail');
  const functionalCounts=transitionCounts(functionalTransitions,'functional_condition','functional_condition_detail');
  const uniqueHhd=new Set(transactions.map(r=>r.device_serial).filter(Boolean)).size;
  const damagedNow=currentRows.filter(r=>String(r.current_physical_condition||'').toLowerCase()==='damaged').length;
  const nonWorkingNow=currentRows.filter(r=>String(r.current_functional_condition||'').toLowerCase()==='not_working').length;
  const available=currentRows.filter(r=>String(r.current_stock_status||'').toLowerCase()==='available').length;
  const assigned=currentRows.filter(r=>String(r.current_stock_status||'').toLowerCase()==='assigned').length;
  const filteredDevices=deviceRows.filter(r=>[r.serial,r.imei,r.holder,r.currentState].join(' ').toLowerCase().includes(search.toLowerCase()));
  const shifts=['A','B','C'].map(shift=>({shift,handovers:transactions.filter(r=>r.shift_code===shift&&r.transaction_type==='handover').length,takeovers:transactions.filter(r=>r.shift_code===shift&&r.transaction_type==='takeover').length}));
  const emailHtml=`<div style="font-family:Arial,sans-serif;color:#172b3a;max-width:760px;margin:auto"><div style="background:#063f3a;color:white;padding:22px 26px;border-radius:14px 14px 0 0"><div style="font-size:11px;letter-spacing:2px;opacity:.8">SHADOWFAX · OPERATIONS CONTROL</div><h1 style="margin:8px 0 4px;font-size:24px">Daily HHD Control Report</h1><div style="opacity:.85">${cell(site)} · ${cell(reportDate)} · Day -1</div></div><div style="padding:20px;border:1px solid #dbe5e3;border-top:0"><table width="100%" cellpadding="8"><tr>${[['Total HHD',currentRows.length],['Deployed',assigned],['Available',available],['Processed',uniqueHhd]].map(([l,v])=>`<td style="background:#f2f7f6;border-radius:8px"><small>${l}</small><h2 style="margin:4px 0">${n(v)}</h2></td>`).join('')}</tr></table><h3>Shift deployment</h3><table width="100%" cellpadding="8" style="border-collapse:collapse"><tr><th align="left">Shift</th><th>Handovers</th><th>Takeovers</th></tr>${shifts.map(s=>`<tr><td>${s.shift}</td><td align="center">${s.handovers}</td><td align="center">${s.takeovers}</td></tr>`).join('')}</table><h3>Condition transitions</h3><p>Physical transitions: ${physicalTransitions.length} events · ${new Set(physicalTransitions.map(x=>x.device_serial)).size} HHDs</p><p>Functional transitions: ${functionalTransitions.length} events · ${new Set(functionalTransitions.map(x=>x.device_serial)).size} HHDs</p><p style="color:#64748b;font-size:11px">Generated from recorded HHD Tracking data. Device-level reconciliation and raw workbook are attached separately.</p></div></div>`;

  const exportRaw=()=>{
    const master=sheetFromObjects('Device Master Raw',inventoryMaster);
    const stock=sheetFromObjects('Inventory Snapshot',currentRows);
    const tx=sheetFromObjects('HOTO Transactions',transactions);
    const cond=sheetFromObjects('Condition Changes',conditionDetails);
    const dev=sheetFromObjects('Device Reconciliation',deviceRows.map(({events,...r})=>({...r,transaction_count:events.length,transaction_ids:events.map(e=>e.id).join('|')})));
    const all=sheetFromObjects('All Ledger Rows',inventory);
    downloadWorkbook([
      {name:'Executive Summary',rows:[['Metric','Value'],['Reporting DC',site],['Reporting date',reportDate],['Total HHD serials',currentRows.length],['Unique HHDs transacted',uniqueHhd],['HOTO rows returned',hoto.length],['HOTO rows in date',transactions.length],['Condition history rows',conditionDetails.length],['IMEI coverage','To be reconciled with serial master']]},
      master,stock,dev,tx,cond,all,
    ],`HHD_Daily_Raw_Data_${site.replace(/[^a-z0-9]/gi,'_')}_${reportDate}.xls`);
  };
  const saveRecipientDraft=async()=>{ const split=(v)=>v.split(/[;,\\n]/).map(x=>x.trim().toLowerCase()).filter(Boolean); setRecipientSaving(true);setRecipientStatus(''); try { await api.saveDailyReportRecipients(site,split(recipients),split(cc),split(bcc),sendEnabled,sendTime);setRecipientStatus('Recipient configuration saved for '+site+'.'); } catch(e){setRecipientStatus(e.message||'Unable to save recipients.');} finally{setRecipientSaving(false);} };
  const copyEmail=async()=>{await navigator.clipboard.writeText(emailHtml);};
  return <div className="ldr-wrap">
    <style>{`
      .ldr-wrap{color:#18333a}.ldr-hero{background:linear-gradient(115deg,#073f3b,#087f70);color:white;border-radius:18px;padding:24px;display:flex;justify-content:space-between;gap:18px;align-items:center}.ldr-hero h2{font-size:25px;margin:6px 0}.ldr-hero p{margin:0;color:#d4ebe6;font-size:13px}.ldr-kicker{font-size:10px;letter-spacing:2px;opacity:.75;font-weight:700}.ldr-tools{display:flex;gap:9px;flex-wrap:wrap;align-items:end}.ldr-tools label{display:grid;gap:5px;font-size:11px;color:#526970}.ldr-tools input,.ldr-mail input{border:1px solid #cfddda;border-radius:8px;padding:9px 11px;background:white;color:#17363b}.ldr-btn{border:0;border-radius:9px;padding:10px 13px;background:#087f70;color:white;font-weight:700;font-size:12px;display:inline-flex;gap:7px;align-items:center;cursor:pointer}.ldr-btn.light{background:white;color:#075c52}.ldr-stats{display:grid;grid-template-columns:repeat(4,minmax(0,1fr));gap:12px;margin:15px 0}.ldr-stat{background:white;border:1px solid #e0eae7;border-radius:13px;padding:15px;display:grid;gap:5px}.ldr-stat-icon{width:34px;height:34px;border-radius:10px;display:grid;place-items:center;background:#e4f4f0;color:#087f70}.ldr-stat-icon.violet{background:#f0eafe;color:#7251b5}.ldr-stat-icon.amber{background:#fff3df;color:#a66a09}.ldr-stat-icon.red{background:#fdeaea;color:#c44b4b}.ldr-stat span{font-size:11px;color:#62777c}.ldr-stat strong{font-size:27px;line-height:1.1}.ldr-stat small{font-size:10px;color:#7b8c90}.ldr-grid{display:grid;grid-template-columns:1.1fr .9fr;gap:14px}.ldr-card{background:white;border:1px solid #e0eae7;border-radius:14px;padding:17px;margin-bottom:14px}.ldr-card h3{margin:0 0 4px;font-size:15px}.ldr-sub{font-size:11px;color:#718489;margin-bottom:13px}.ldr-bars{display:grid;gap:14px}.ldr-bar-label{display:flex;justify-content:space-between;font-size:12px}.ldr-bar-track{height:9px;background:#edf3f1;border-radius:10px;overflow:hidden;margin-top:6px}.ldr-bar-track i{display:block;height:100%;background:linear-gradient(90deg,#0c9b83,#70c9b1);border-radius:10px}.ldr-bar-row small{color:#829398;font-size:10px}.ldr-table{width:100%;border-collapse:collapse;font-size:11px}.ldr-table th{text-align:left;background:#f3f7f6;color:#5b7275;padding:9px;white-space:nowrap}.ldr-table td{padding:9px;border-bottom:1px solid #edf1f0;vertical-align:top}.ldr-table-wrap{overflow:auto;max-height:440px}.ldr-tabs{display:flex;gap:7px;margin:14px 0;flex-wrap:wrap}.ldr-tabs button{border:1px solid #d5e2df;background:white;border-radius:8px;padding:8px 12px;font-size:11px;color:#496267}.ldr-tabs button.active{background:#073f3b;color:white;border-color:#073f3b}.ldr-mail{display:grid;grid-template-columns:1fr 1fr;gap:10px}.ldr-mail label{display:grid;gap:5px;font-size:11px;color:#61777b}.ldr-email-preview{border:1px solid #dce7e4;border-radius:10px;overflow:hidden}.ldr-alert{padding:11px;border-radius:9px;background:#fff5e6;color:#8b5b0b;font-size:11px;margin:12px 0}.ldr-error{background:#fff0f0;color:#a43333;padding:12px;border-radius:10px;margin:12px 0}@media(max-width:850px){.ldr-stats{grid-template-columns:repeat(2,1fr)}.ldr-grid{grid-template-columns:1fr}.ldr-hero{display:block}.ldr-tools{margin-top:16px}.ldr-mail{grid-template-columns:1fr}}@media print{.ldr-tools,.ldr-tabs,.ldr-mail{display:none}.ldr-wrap{background:white}}
    `}</style>
    <div className="ldr-hero"><div><div className="ldr-kicker">LEADERSHIP DAILY BRIEF · DAY -1</div><h2>HHD Control Tower</h2><p>{site} · {reportDate} · Device-level deployment and condition intelligence</p></div><div className="ldr-tools"><label>Reporting date<input type="date" value={reportDate} onChange={e=>setReportDate(e.target.value)}/></label><button className="ldr-btn light" onClick={load} disabled={loading}><RefreshCw size={15}/> Refresh</button><button className="ldr-btn light" onClick={exportRaw} disabled={!canExport}><Download size={15}/> Excel raw pack</button></div></div>
    {error&&<div className="ldr-error">{error}</div>}
    <div className="ldr-alert">Current scope is limited to {site}. HHD identity is based on Serial Number. The workbook retains missing identifiers and unmatched records rather than excluding them.</div>
    <div className="ldr-stats">
      <Stat label="Total HHD inventory" value={currentRows.length} note="Unique serials in current site ledger" icon={Boxes}/>
      <Stat label="Currently deployed" value={assigned} note="Current assigned stock state" icon={Smartphone} tone="violet"/>
      <Stat label="Available Operations stock" value={available} note="Current available stock state" icon={Activity}/>
      <Stat label="Unique HHDs transacted" value={uniqueHhd} note="Day -1 HOTO device count" icon={RefreshCw} tone="amber"/>
    </div>
    <div className="ldr-grid">
      <section className="ldr-card"><h3>Shift deployment pulse</h3><div className="ldr-sub">Transactions and distinct device-level activity · {reportDate}</div><div className="ldr-bars">{shifts.map(s=><div key={s.shift}><div className="ldr-bar-label"><b>Shift {s.shift}</b><strong>{n(s.handovers)} handovers · {n(s.takeovers)} takeovers</strong></div><Bar label="Handovers" value={s.handovers} max={Math.max(1,...shifts.flatMap(x=>[x.handovers,x.takeovers]))}/><Bar label="Takeovers" value={s.takeovers} max={Math.max(1,...shifts.flatMap(x=>[x.handovers,x.takeovers]))}/></div>)}</div></section>
      <section className="ldr-card"><h3>Current condition exposure</h3><div className="ldr-sub">Current position snapshot · {site}</div><div className="ldr-stats" style={{gridTemplateColumns:'repeat(2,1fr)',margin:'8px 0'}}><Stat label="Damaged" value={damagedNow} note="Physical condition" icon={AlertTriangle} tone="amber"/><Stat label="Non-working" value={nonWorkingNow} note="Functional condition" icon={Wrench} tone="red"/></div><div className="ldr-sub">Inventory rows are based on the device master joined to stock positions; unknown conditions remain unclassified.</div></section>
    </div>
    <section className="ldr-card"><h3>Condition transitions</h3><div className="ldr-sub">Counts below represent unique HHDs per transition and detail category, with event counts shown separately.</div><div className="ldr-grid">
      <div><h4 style={{fontSize:12}}>Physical: Good → Damaged and other transitions</h4><div className="ldr-table-wrap"><table className="ldr-table"><thead><tr><th>Transition</th><th>Damage category</th><th>HHDs</th><th>Events</th></tr></thead><tbody>{physicalCounts.map((r,i)=><tr key={i}><td>{r.label}</td><td>{r.detail}</td><td>{r.devices}</td><td>{r.events}</td></tr>)}{!physicalCounts.length&&<tr><td colSpan="4">No physical transition records for this date.</td></tr>}</tbody></table></div></div>
      <div><h4 style={{fontSize:12}}>Functional: Working → Non-working and other transitions</h4><div className="ldr-table-wrap"><table className="ldr-table"><thead><tr><th>Transition</th><th>Failure category</th><th>HHDs</th><th>Events</th></tr></thead><tbody>{functionalCounts.map((r,i)=><tr key={i}><td>{r.label}</td><td>{r.detail}</td><td>{r.devices}</td><td>{r.events}</td></tr>)}{!functionalCounts.length&&<tr><td colSpan="4">No functional transition records for this date.</td></tr>}</tbody></table></div></div>
    </div></section>
    <div className="ldr-tabs">{[['overview','Overview'],['devices','Device reconciliation'],['email','Email distribution']].map(([id,label])=><button key={id} className={activeTab===id?'active':''} onClick={()=>setActiveTab(id)}>{label}</button>)}</div>
    {activeTab==='devices'&&<section className="ldr-card"><div style={{display:'flex',justifyContent:'space-between',gap:10,alignItems:'center',flexWrap:'wrap'}}><div><h3>Device-level deployment reconciliation</h3><div className="ldr-sub">One row per HHD serial; transaction totals are not treated as pending device counts.</div></div><label style={{display:'flex',gap:7,alignItems:'center',fontSize:11}}><Search size={14}/><input value={search} onChange={e=>setSearch(e.target.value)} placeholder="Search serial / IMEI / holder"/></label></div><div className="ldr-table-wrap"><table className="ldr-table"><thead><tr><th>Serial</th><th>IMEI</th><th>Current state</th><th>Holder ID</th><th>Latest event</th><th>Last event holder</th><th>Reconciliation</th><th>Handover</th><th>Takeover</th><th>Events</th><th>Latest movement</th></tr></thead><tbody>{filteredDevices.map(r=><tr key={r.serial}><td><b>{r.serial}</b></td><td>{r.imei||'Missing'}</td><td>{human(r.currentState)}</td><td>{r.holder||'—'}</td><td>{human(r.latestEventType)}</td><td>{r.latestEventHolder}</td><td>{r.reconciliationStatus}</td><td>{r.handover}</td><td>{r.takeover}</td><td>{r.events.length}</td><td>{r.lastMovement?new Date(r.lastMovement).toLocaleString('en-IN'):'—'}</td></tr>)}</tbody></table></div></section>}
    {activeTab==='email'&&<section className="ldr-card"><h3>Daily email distribution</h3><div className="ldr-sub">Recipient configuration is a local draft in this preview. It will be made DC-specific and centrally stored before activation.</div><div className="ldr-mail"><label>To recipients (comma-separated)<input value={recipients} onChange={e=>setRecipients(e.target.value)} placeholder="leadership@company.com, ops@company.com"/></label><label>CC recipients<input value={cc} onChange={e=>setCc(e.target.value)} placeholder="regional.ops@company.com"/></label><label>BCC recipients<input value={bcc} onChange={e=>setBcc(e.target.value)} placeholder="audit@company.com"/></label><label>Daily send time (IST)<input type="time" value={sendTime} onChange={e=>setSendTime(e.target.value)}/></label></div><label style={{display:'flex',gap:8,alignItems:'center',marginTop:12,fontSize:12}}><input type="checkbox" checked={sendEnabled} onChange={e=>setSendEnabled(e.target.checked)}/> Enable scheduled email for this DC (delivery remains inactive until sender setup is completed)</label><div style={{display:'flex',gap:8,marginTop:12,flexWrap:'wrap'}}><button className="ldr-btn" onClick={saveRecipientDraft} disabled={recipientSaving}>{recipientSaving?'Saving…':'Save DC recipients'}</button><button className="ldr-btn" onClick={copyEmail}><Mail size={15}/> Copy email HTML</button></div><div className="ldr-alert">Recipient configuration is stored centrally against this DC. Scheduled sending is not active yet: the email provider and delivery job must be configured and tested before any report is sent. No email is sent by saving this setting.</div>{recipientStatus&&<div className="ldr-sub">{recipientStatus}</div>}<div className="ldr-email-preview" style={{marginTop:12,padding:12}}><div style={{fontSize:11,color:'#647b7d',marginBottom:8}}>EMAIL LAYOUT PREVIEW</div><div dangerouslySetInnerHTML={{__html:emailHtml}}/></div></section>}
    {activeTab==='overview'&&<section className="ldr-card"><h3>Report coverage & controls</h3><div className="ldr-sub">The workbook includes source-level data from the available APIs, plus device reconciliation.</div><div className="ldr-table-wrap"><table className="ldr-table"><tbody><tr><th>Inventory source rows</th><td>{n(inventory.length)}</td><th>Distinct current serials</th><td>{n(currentRows.length)}</td></tr><tr><th>HOTO rows returned</th><td>{n(hoto.length)}</td><th>HOTO rows on date</th><td>{n(transactions.length)}</td></tr><tr><th>Condition changes on date</th><td>{n(condition?.summary?.total_changes||0)}</td><th>Condition detail rows</th><td>{n(conditionDetails.length)}</td></tr><tr><th>HOTO list limit</th><td>500 rows</td><th>IMEI completeness</th><td>Serial reconciliation pending</td></tr></tbody></table></div></section>}
    {loading&&<div className="ldr-sub">Loading report data…</div>}
  </div>;
}
