import { useCallback, useEffect, useMemo, useState } from 'react';
import { Activity, Download, RefreshCw, Search, Users, Smartphone, ArrowLeftRight } from 'lucide-react';
import { operationsApi } from './operationsApi.js';
import ReportDateFilter, { getReportDateRange } from './ReportDateFilter.jsx';

const fmt = (v) => new Intl.NumberFormat('en-IN').format(Number(v) || 0);
const label = (v) => String(v || '—').replaceAll('_',' ').replace(/\b\w/g, c => c.toUpperCase());
const csv = (rows, fields, filename) => {
  const cell = (v) => '"' + String(v ?? '').replace(/"/g,'""') + '"';
  const lines = [fields.map(f => cell(f.label)).join(',')];
  rows.forEach(row => lines.push(fields.map(f => cell(row[f.key])).join(',')));
  const url = URL.createObjectURL(new Blob(['\uFEFF' + lines.join('\r\n')], {type:'text/csv;charset=utf-8;'}));
  const a = document.createElement('a'); a.href=url; a.download=filename; a.click(); URL.revokeObjectURL(url);
};

export default function ProcessWiseDeploymentReport({ site }) {
  const [report,setReport] = useState(null);
  const [loading,setLoading] = useState(false);
  const [error,setError] = useState('');
  const [tab,setTab] = useState('overview');
  const [dateRange,setDateRange] = useState(() => getReportDateRange('today'));
  const [shift,setShift] = useState('all');
  const [department,setDepartment] = useState('all');
  const [search,setSearch] = useState('');

  const load = useCallback(async () => {
    if (!site) return;
    setLoading(true); setError('');
    try {
      const result = await operationsApi.getProcessWiseHhdDeployment(site,{
        fromDate:dateRange.fromDate,toDate:dateRange.toDate,shift:shift === 'all' ? null : shift,
        department:department === 'all' ? null : department,search
      });
      setReport(result || null);
    } catch(e) { setError(e.message || 'Process-wise report could not be loaded.'); }
    finally { setLoading(false); }
  },[site,dateRange,shift,department,search]);

  useEffect(() => { load(); },[load]);
  const overview = report?.summary || {};
  const processes = report?.by_process || [];
  const shifts = report?.by_shift || [];
  const holders = report?.by_holder || [];
  const transactions = report?.transactions || [];
  const current = report?.current_stock || [];
  const departments = useMemo(() => [...new Set(processes.map(r => r.department).filter(Boolean))].sort(),[processes]);
  const exportRows = () => csv(transactions,[
    {label:'Business Date',key:'business_date'},{label:'Shift',key:'shift_code'},
    {label:'Event',key:'transaction_type'},{label:'Site',key:'site_code'},
    {label:'HHD Serial',key:'device_serial'},{label:'GC/TL Name',key:'holder_name'},
    {label:'Employee ID',key:'holder_employee_id'},{label:'Scanned ID',key:'scanned_id'},{label:'Effective Valinor ID',key:'effective_valinor_id'},
    {label:'Sub Cost Center',key:'sub_cost_center'},{label:'Department / Process',key:'department'},{label:'Central Status',key:'central_status'},
    {label:'Mapping Source',key:'mapping_source_tab'},{label:'Performed At',key:'performed_at'},
    {label:'Physical Condition',key:'physical_condition'},{label:'Functional Condition',key:'functional_condition'}
  ],'HHD_Process_Wise_Deployment_'+site+'.csv');

  return <div className="ol-process-report">
    <section className="ol-panel">
      <header className="ol-panel-head">
        <div><h3>Process-wise HHD Deployment</h3><p>HOTO deployment and return activity attributed by Valinor ID. Source mapping: Tauru Departments.</p></div>
        <div className="ol-actions-inline">
          <button className="ol-button ol-button-secondary" onClick={exportRows} disabled={!transactions.length}><Download size={15}/> Export CSV</button>
          <button className="ol-button ol-button-secondary" onClick={load} disabled={loading}><RefreshCw size={15}/> {loading?'Refreshing…':'Refresh'}</button>
        </div>
      </header>
      <div className="ol-holder-filters">
        <ReportDateFilter value={dateRange} onChange={setDateRange}/>
        <label className="ol-field"><span>Shift</span><select value={shift} onChange={e=>setShift(e.target.value)}><option value="all">All shifts</option><option value="A">Shift A</option><option value="B">Shift B</option><option value="C">Shift C</option></select></label>
        <label className="ol-field"><span>Process</span><select value={department} onChange={e=>setDepartment(e.target.value)}><option value="all">All processes</option>{departments.map(d=><option key={d} value={d}>{d}</option>)}</select></label>
        <label className="ol-field"><span>GC/TL name or Valinor ID</span><input value={search} onChange={e=>setSearch(e.target.value)} placeholder="Search holder / Valinor ID"/></label>
      </div>
      {error && <div className="ol-alert ol-alert-error">{error}</div>}
      <div className="ol-metric-grid">
        <div className="ol-metric"><div className="ol-metric-icon ol-metric-blue"><ArrowLeftRight size={18}/></div><span>Gross handovers</span><strong>{fmt(overview.gross_handovers)}</strong><small>Events in selected period</small></div>
        <div className="ol-metric"><div className="ol-metric-icon ol-metric-amber"><Activity size={18}/></div><span>Takeovers</span><strong>{fmt(overview.takeovers)}</strong><small>Return events in selected period</small></div>
        <div className="ol-metric"><div className="ol-metric-icon ol-metric-violet"><Users size={18}/></div><span>Net movement</span><strong>{fmt(overview.net_movement)}</strong><small>Handovers minus takeovers</small></div>
        <div className="ol-metric"><div className="ol-metric-icon ol-metric-blue"><Smartphone size={18}/></div><span>Current process stock</span><strong>{fmt(overview.current_process_stock)}</strong><small>Unique devices currently with mapped GC/TL holders</small></div>
      </div>
      <div className="ol-tabs">
        {[
          ['overview','Process overview'],['shift','Shift breakdown'],['holders','GC/TL details'],['transactions','Device transactions']
        ].map(([id,name])=><button key={id} className={tab===id?'active':''} onClick={()=>setTab(id)}>{name}</button>)}
      </div>
      {tab==='overview' && <div className="ol-simple-table"><table><thead><tr><th>Department / Process</th><th>Gross handovers</th><th>Takeovers</th><th>Net movement</th><th>Current stock</th><th>Unmapped events</th></tr></thead><tbody>{processes.map(r=><tr key={r.department}><td><strong>{r.department}</strong></td><td>{fmt(r.gross_handovers)}</td><td>{fmt(r.takeovers)}</td><td>{fmt(r.net_movement)}</td><td>{fmt(r.current_stock)}</td><td>{fmt(r.unmapped_events)}</td></tr>)}{!processes.length&&<tr><td colSpan="6">No process records returned. Check mapping data and report permissions.</td></tr>}</tbody></table></div>}
      {tab==='shift' && <div className="ol-simple-table"><table><thead><tr><th>Business date</th><th>Shift</th><th>Process</th><th>Handovers</th><th>Takeovers</th><th>Net movement</th></tr></thead><tbody>{shifts.map((r,i)=><tr key={i}><td>{r.business_date}</td><td>{r.shift_code}</td><td>{r.department}</td><td>{fmt(r.gross_handovers)}</td><td>{fmt(r.takeovers)}</td><td>{fmt(r.net_movement)}</td></tr>)}{!shifts.length&&<tr><td colSpan="6">No shift activity found for these filters.</td></tr>}</tbody></table></div>}
      {tab==='holders' && <div className="ol-simple-table"><table><thead><tr><th>GC/TL Name</th><th>Employee ID</th><th>Scanned ID</th><th>Effective Valinor ID</th><th>Sub Cost Center</th><th>Department</th><th>Central Status</th><th>Handovers</th><th>Takeovers</th><th>Current HHDs</th></tr></thead><tbody>{holders.map((r,i)=><tr key={i}><td><strong>{r.holder_name||'—'}</strong></td><td>{r.holder_employee_id||'—'}</td><td className="ol-mono">{r.scanned_id||'—'}</td><td className="ol-mono">{r.effective_valinor_id||'—'}</td><td>{r.sub_cost_center||'—'}</td><td>{r.department||'Unmapped / Mapping Required'}</td><td>{r.central_status||'—'}</td><td>{fmt(r.gross_handovers)}</td><td>{fmt(r.takeovers)}</td><td>{fmt(r.current_stock)}</td></tr>)}{!holders.length&&<tr><td colSpan="10">No holder details found.</td></tr>}</tbody></table></div>}
      {tab==='transactions' && <div className="ol-simple-table"><table><thead><tr><th>Business date</th><th>Shift</th><th>Event</th><th>HHD Serial</th><th>GC/TL</th><th>Scanned ID</th><th>Effective Valinor ID</th><th>Sub Cost Center</th><th>Process</th><th>Central Status</th><th>Timestamp</th></tr></thead><tbody>{transactions.map(r=><tr key={r.id}><td>{r.business_date||'—'}</td><td>{r.shift_code||'—'}</td><td>{label(r.transaction_type)}</td><td className="ol-mono">{r.device_serial}</td><td>{r.holder_name||r.holder_employee_id||'—'}</td><td className="ol-mono">{r.scanned_id||'—'}</td><td className="ol-mono">{r.effective_valinor_id||'—'}</td><td>{r.sub_cost_center||'—'}</td><td>{r.department||'Unmapped / Mapping Required'}</td><td>{r.central_status||'—'}</td><td>{r.performed_at?new Date(r.performed_at).toLocaleString('en-IN'):'—'}</td></tr>)}{!transactions.length&&<tr><td colSpan="11">No completed HOTO transactions found.</td></tr>}</tbody></table></div>}
      <p className="ol-form-note">Current stock is a live device-level count and is not restricted by the selected date range. Historical transactions retain their recorded process attribution. Mapping source is isolated to this report; Shift-wise HHD Deployment is unchanged. Last refreshed: {report?.refreshed_at ? new Date(report.refreshed_at).toLocaleString('en-IN') : '—'}.</p>
    </section>
  </div>;
}
