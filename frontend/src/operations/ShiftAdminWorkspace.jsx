import { useCallback, useEffect, useState } from 'react';
import { Clock3, RefreshCw, Save, CalendarClock, AlertTriangle, CheckCircle2 } from 'lucide-react';
import { operationsApi } from './operationsApi.js';

const DEFAULTS = [
  { code: 'A', start: '08:00', end: '17:00' },
  { code: 'B', start: '14:00', end: '23:00' },
  { code: 'C', start: '23:00', end: '08:00' },
];
const nowKolkataInput = () => new Intl.DateTimeFormat('sv-SE', {
  timeZone: 'Asia/Kolkata', year: 'numeric', month: '2-digit', day: '2-digit',
  hour: '2-digit', minute: '2-digit', hourCycle: 'h23',
}).format(new Date()).replace(' ', 'T');
const normalizeTime = (value) => {
  if (!value) return '';
  const match = String(value).trim().match(/^([01]\\d|2[0-3]):([0-5]\\d)(?::[0-5]\\d(?:\\.\\d+)?)?$/);
  return match ? `${match[1]}:${match[2]}` : '';
};
const normalizeShift = (shift) => ({
  ...shift,
  start: normalizeTime(shift?.start),
  end: normalizeTime(shift?.end),
});
const displayTime = (value) => value ? new Date(value).toLocaleString('en-IN', { timeZone: 'Asia/Kolkata' }) : '—';

function AdminPanel({ title, subtitle, children, action }) {
  return <section className="ol-panel"><header className="ol-panel-head"><div><h3>{title}</h3>{subtitle && <p>{subtitle}</p>}</div>{action}</header>{children}</section>;
}
function AdminField({ label, children, hint }) {
  return <label className="ol-field"><span>{label}</span>{children}{hint && <small>{hint}</small>}</label>;
}

export default function ShiftAdminWorkspace({ site, onSaved }) {
  const [versions, setVersions] = useState([]);
  const [active, setActive] = useState(null);
  const [effectiveFrom, setEffectiveFrom] = useState(nowKolkataInput);
  const [shifts, setShifts] = useState(DEFAULTS);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');

  const refresh = useCallback(async () => {
    if (!site) return;
    const [history, current] = await Promise.all([
      operationsApi.listSiteShiftSchedules(site),
      operationsApi.getActiveShifts(site),
    ]);
    setVersions(Array.isArray(history) ? history : []);
    setActive(current || null);
    const latest = (Array.isArray(history) ? history : []).slice().sort((a, b) =>
      String(b.effective_from).localeCompare(String(a.effective_from)))[0];
    if (latest?.shifts) setShifts(latest.shifts.map(normalizeShift));
  }, [site]);

  useEffect(() => {
    setError(''); setNotice('');
    refresh().catch((e) => setError(e.message || 'Shift configuration could not be loaded.'));
  }, [refresh]);

  const updateShift = (code, field, value) => setShifts((rows) =>
    rows.map((row) => row.code === code ? { ...row, [field]: value } : row));

  const save = async (e) => {
    e.preventDefault();
    setBusy(true); setError(''); setNotice('');
    try {
      if (shifts.length !== 3 || new Set(shifts.map((s) => s.code)).size !== 3) {
        throw new Error('Configure Shift A, B and C exactly once.');
      }
      for (const s of shifts) {
        const start = normalizeTime(s.start);\n        const end = normalizeTime(s.end);\n        if (!start || !end || start === end) {
          throw new Error(`Shift ${s.code} requires valid, non-identical start and end times.`);
        }
      }
      const effectiveAt = `${effectiveFrom}:00+05:30`;
      const payload = shifts.map(normalizeShift);\n      const result = await operationsApi.saveSiteShiftSchedule(site, effectiveAt, payload);
      setNotice(`Schedule version ${result.version} saved. Overlap: ${result.overlap_minutes} minute(s); gaps: ${result.gap_minutes} minute(s).`);
      await refresh();
      if (onSaved) await onSaved();
    } catch (e2) { setError(e2.message || 'Shift schedule could not be saved.'); }
    finally { setBusy(false); }
  };

  const activeRows = active?.active_shifts || [];
  return <div>
    <div className="ol-metric-grid">
      <div className="ol-metric"><div className="ol-metric-icon ol-metric-blue"><Clock3 size={18}/></div><span>Site</span><strong style={{fontSize: '1rem'}}>{site || '—'}</strong><small>Site-specific calendar</small></div>
      <div className="ol-metric"><div className="ol-metric-icon ol-metric-violet"><CalendarClock size={18}/></div><span>Schedule version</span><strong>{active?.schedule_version ?? '—'}</strong><small>Effective at server time</small></div>
      <div className="ol-metric"><div className="ol-metric-icon ol-metric-amber"><Clock3 size={18}/></div><span>Active shifts</span><strong>{activeRows.length}</strong><small>{active?.local_time || 'Database time loading'}</small></div>
    </div>

    <AdminPanel title="Site shift configuration" subtitle="All changes create a new effective-dated version. Existing HOTO and verification records keep their original schedule and shift timestamps."
      action={<button type="button" className="ol-button ol-button-secondary" onClick={() => refresh().catch((e) => setError(e.message))} disabled={busy}><RefreshCw size={14}/> Refresh</button>}>
      <form className="ol-form-grid" onSubmit={save}>
        <AdminField label="Effective from (Asia/Kolkata)" hint="Use a future date/time to schedule a change.">
          <input type="datetime-local" value={effectiveFrom} onChange={(e) => setEffectiveFrom(e.target.value)} required/>
        </AdminField>
        <div className="ol-form-note">Timezone: Asia/Kolkata · Start inclusive · End exclusive · Shift C crosses midnight and uses the date on which it starts as its business date.</div>
        {shifts.map((s) => <div className="ol-form-grid ol-form-compact" key={s.code}>
          <strong>Shift {s.code}</strong>
          <AdminField label="Start time"><input type="time" value={s.start} onChange={(e) => updateShift(s.code, 'start', e.target.value)} required/></AdminField>
          <AdminField label="End time"><input type="time" value={s.end} onChange={(e) => updateShift(s.code, 'end', e.target.value)} required/></AdminField>
        </div>)}
        <div className="ol-form-actions"><button type="submit" className="ol-button ol-button-primary" disabled={busy}><Save size={15}/>{busy ? 'Saving…' : 'Save new schedule version'}</button></div>
      </form>
      <div className="ol-form-note">The database calculates current shift windows; the browser clock is not used for HOTO, verification or return transactions.</div>
    </AdminPanel>

    <AdminPanel title="Currently active server shifts" subtitle={`Server time · ${active?.timezone || 'Asia/Kolkata'} · ${active?.local_time || '—'}`}>
      {activeRows.length ? <div className="ol-shift-cards">{activeRows.map((s) => <div key={s.code} className="ol-panel"><strong>Shift {s.code}</strong><p>{s.start}–{s.end}</p><small>{displayTime(s.shift_start_at)} → {displayTime(s.shift_end_at)}</small></div>)}</div>
      : <div className="ol-alert ol-alert-info">No configured shift is active at the current database time.</div>}
    </AdminPanel>

    <AdminPanel title="Schedule version history" subtitle="Previous configurations remain retained and are never overwritten.">
      <div className="ol-simple-table"><table><thead><tr><th>Version</th><th>Effective from</th><th>Shift A</th><th>Shift B</th><th>Shift C</th><th>Created by</th><th>Created at</th></tr></thead>
        <tbody>{versions.map((v) => <tr key={v.id}><td><strong>{v.version}</strong></td><td>{displayTime(v.effective_from)}</td>
          {['A','B','C'].map((code) => { const s = (v.shifts || []).find((x) => x.code === code); return <td key={code}>{s ? `${s.start}–${s.end}` : '—'}</td>; })}
          <td>{v.created_by || 'System seed'}</td><td>{displayTime(v.created_at)}</td></tr>)}</tbody>
      </table>{!versions.length && <div className="ol-empty">No shift schedule versions found for this site.</div>}</div>
    </AdminPanel>

    {error && <div className="ol-alert ol-alert-error"><AlertTriangle size={16}/>{error}</div>}
    {notice && <div className="ol-alert ol-alert-info"><CheckCircle2 size={16}/>{notice}</div>}
  </div>;
}
