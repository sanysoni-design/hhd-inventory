import React from 'react';

const dateInIndia = (date = new Date()) => {
  const parts = new Intl.DateTimeFormat('en-CA', {
    timeZone: 'Asia/Kolkata', year: 'numeric', month: '2-digit', day: '2-digit',
  }).formatToParts(date);
  const values = Object.fromEntries(parts.map((part) => [part.type, part.value]));
  return `${values.year}-${values.month}-${values.day}`;
};

const shiftDate = (isoDate, days) => {
  const [year, month, day] = isoDate.split('-').map(Number);
  const date = new Date(Date.UTC(year, month - 1, day + days));
  return date.toISOString().slice(0, 10);
};

export const getReportDateRange = (preset = 'today') => {
  const today = dateInIndia();
  if (preset === 'tomorrow') {
    const date = shiftDate(today, 1);
    return { preset, fromDate: date, toDate: date };
  }
  if (preset === 'yesterday') {
    const date = shiftDate(today, -1);
    return { preset, fromDate: date, toDate: date };
  }
  if (preset === 'this-week') {
    const weekday = new Date(`${today}T00:00:00Z`).getUTCDay();
    const mondayOffset = weekday === 0 ? -6 : 1 - weekday;
    return { preset, fromDate: shiftDate(today, mondayOffset), toDate: shiftDate(today, mondayOffset + 6) };
  }
  if (preset === 'this-month') {
    return { preset, fromDate: `${today.slice(0, 7)}-01`, toDate: shiftDate(`${today.slice(0, 7)}-01`, new Date(Date.UTC(Number(today.slice(0,4)), Number(today.slice(5,7)), 0)).getUTCDate() - 1) };
  }
  if (preset === 'custom') return { preset, fromDate: today, toDate: today };
  return { preset: 'today', fromDate: today, toDate: today };
};

export default function ReportDateFilter({ value, onChange }) {
  const range = value || getReportDateRange('today');
  const selectPreset = (preset) => onChange(getReportDateRange(preset));
  const updateCustomDate = (key, date) => onChange({ ...range, preset: 'custom', [key]: date });
  return (
    <div className="ol-report-date-filter">
      <label className="ol-field">
        <span>Reporting period</span>
        <select value={range.preset} onChange={(event) => selectPreset(event.target.value)}>
          <option value="today">Today</option>
          <option value="tomorrow">Tomorrow</option>
          <option value="yesterday">Yesterday</option>
          <option value="this-week">This week</option>
          <option value="this-month">This month</option>
          <option value="custom">Custom</option>
        </select>
      </label>
      {range.preset === 'custom' && <>
        <label className="ol-field"><span>From date</span><input type="date" value={range.fromDate} onChange={(event) => updateCustomDate('fromDate', event.target.value)}/></label>
        <label className="ol-field"><span>To date</span><input type="date" min={range.fromDate} value={range.toDate} onChange={(event) => updateCustomDate('toDate', event.target.value)}/></label>
      </>}
    </div>
  );
}
