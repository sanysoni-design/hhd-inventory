import { useMemo, useState } from 'react';
import { AlertTriangle, CheckCircle2, Download, FileSpreadsheet, Upload, XCircle } from 'lucide-react';
import { operationsApi } from './operationsApi.js';

const OWNER_VALUES = ['operations', 'superstore', 'it', 'in_transit', 'vendor'];
const STOCK_VALUES = ['available', 'in_transit', 'quarantined', 'maintenance', 'lost', 'retired'];
const PHYSICAL_VALUES = ['good', 'damaged', 'unknown'];
const FUNCTIONAL_VALUES = ['working', 'not_working', 'unknown'];
const MAX_ROWS = 1000;
const clean = (value) => String(value ?? '').trim();
const keyOf = (value) => clean(value).toLowerCase().replace(/[^a-z0-9]/g, '');

function parseDelimited(source) {
  const firstLine = source.split(/\r?\n/, 1)[0] || '';
  const candidates = [',', '\t', ';'];
  const delimiter = candidates.sort((a, b) => firstLine.split(b).length - firstLine.split(a).length)[0];
  const rows = [];
  let row = [], value = '', quoted = false;
  for (let i = 0; i < source.length; i += 1) {
    const ch = source[i];
    if (ch === '"') {
      if (quoted && source[i + 1] === '"') { value += '"'; i += 1; }
      else quoted = !quoted;
    } else if (ch === delimiter && !quoted) {
      row.push(value); value = '';
    } else if ((ch === '\n' || ch === '\r') && !quoted) {
      if (ch === '\r' && source[i + 1] === '\n') i += 1;
      row.push(value); value = '';
      if (row.some((cell) => clean(cell))) rows.push(row);
      row = [];
    } else value += ch;
  }
  row.push(value);
  if (row.some((cell) => clean(cell))) rows.push(row);
  return rows;
}

async function unzipEntry(bytes, name) {
  const view = new DataView(bytes);
  let end = -1;
  for (let i = view.byteLength - 22; i >= Math.max(0, view.byteLength - 65557); i -= 1) {
    if (view.getUint32(i, true) === 0x06054b50) { end = i; break; }
  }
  if (end < 0) throw new Error('This Excel file is not a valid XLSX workbook.');
  const entries = view.getUint16(end + 10, true);
  let cursor = view.getUint32(end + 16, true);
  const decoder = new TextDecoder();
  for (let i = 0; i < entries; i += 1) {
    if (view.getUint32(cursor, true) !== 0x02014b50) throw new Error('The XLSX archive directory is invalid.');
    const method = view.getUint16(cursor + 10, true);
    const compressedSize = view.getUint32(cursor + 20, true);
    const nameLength = view.getUint16(cursor + 28, true);
    const extraLength = view.getUint16(cursor + 30, true);
    const commentLength = view.getUint16(cursor + 32, true);
    const localOffset = view.getUint32(cursor + 42, true);
    const entryName = decoder.decode(new Uint8Array(bytes, cursor + 46, nameLength));
    if (entryName === name) {
      const localNameLength = view.getUint16(localOffset + 26, true);
      const localExtraLength = view.getUint16(localOffset + 28, true);
      const dataOffset = localOffset + 30 + localNameLength + localExtraLength;
      const compressed = new Uint8Array(bytes, dataOffset, compressedSize);
      if (method === 0) return decoder.decode(compressed);
      if (method !== 8 || typeof DecompressionStream === 'undefined') {
        throw new Error('This browser cannot decompress this XLSX workbook. Save it as CSV and upload again.');
      }
      const stream = new Blob([compressed]).stream().pipeThrough(new DecompressionStream('deflate-raw'));
      return decoder.decode(await new Response(stream).arrayBuffer());
    }
    cursor += 46 + nameLength + extraLength + commentLength;
  }
  return null;
}

function columnIndex(reference) {
  const letters = String(reference || '').replace(/[0-9]/g, '');
  let value = 0;
  for (const letter of letters) value = value * 26 + letter.charCodeAt(0) - 64;
  return value - 1;
}

async function parseXlsx(file) {
  const bytes = await file.arrayBuffer();
  const workbookXml = await unzipEntry(bytes, 'xl/workbook.xml');
  const relsXml = await unzipEntry(bytes, 'xl/_rels/workbook.xml.rels');
  if (!workbookXml || !relsXml) throw new Error('The XLSX workbook structure could not be read.');
  const workbook = new DOMParser().parseFromString(workbookXml, 'application/xml');
  const rels = new DOMParser().parseFromString(relsXml, 'application/xml');
  const sheet = workbook.getElementsByTagName('sheet')[0];
  if (!sheet) throw new Error('The workbook does not contain a worksheet.');
  const relId = sheet.getAttribute('r:id') || sheet.getAttributeNS('http://schemas.openxmlformats.org/officeDocument/2006/relationships', 'id');
  const relation = Array.from(rels.getElementsByTagName('Relationship')).find((item) => item.getAttribute('Id') === relId);
  if (!relation) throw new Error('The first worksheet could not be located.');
  const target = relation.getAttribute('Target').replace(/^\/+/, '');
  const sheetPath = target.startsWith('xl/') ? target : 'xl/' + target;
  const sheetXml = await unzipEntry(bytes, sheetPath);
  if (!sheetXml) throw new Error('The first worksheet is empty or missing.');
  const sharedXml = await unzipEntry(bytes, 'xl/sharedStrings.xml');
  const shared = sharedXml
    ? Array.from(new DOMParser().parseFromString(sharedXml, 'application/xml').getElementsByTagName('si')).map((item) => item.textContent || '')
    : [];
  const doc = new DOMParser().parseFromString(sheetXml, 'application/xml');
  const rows = [];
  for (const rowNode of Array.from(doc.getElementsByTagName('row'))) {
    const cells = [];
    for (const cell of Array.from(rowNode.getElementsByTagName('c'))) {
      const index = columnIndex(cell.getAttribute('r'));
      const type = cell.getAttribute('t');
      const valueNode = cell.getElementsByTagName('v')[0];
      let value = valueNode?.textContent || '';
      if (type === 's') value = shared[Number(value)] ?? '';
      else if (type === 'inlineStr') value = cell.getElementsByTagName('is')[0]?.textContent || '';
      cells[index] = value;
    }
    if (cells.some((value) => clean(value))) rows.push(cells);
  }
  return rows;
}

function normalizeRows(matrix, defaultSite) {
  if (!matrix.length) throw new Error('The uploaded file has no data rows.');
  const headers = matrix[0].map(keyOf);
  const aliases = {
    device_serial: ['deviceserial', 'serial', 'assetserial', 'hhdserial', 'serialnumber', 'imei', 'imeinumber', 'barcode'],
    site_code: ['sitecode', 'site', 'location', 'hub'],
    owner_department: ['ownerdepartment', 'department', 'owner', 'currentownerdepartment'],
    stock_state: ['stockstate', 'stockstatus', 'status'],
    physical_condition: ['physicalcondition', 'physicalstatus'],
    functional_condition: ['functionalcondition', 'functionalstatus'],
  };
  const indexes = Object.fromEntries(Object.entries(aliases).map(([field, names]) => [field, headers.findIndex((header) => names.includes(header))]));
  if (indexes.device_serial < 0) throw new Error('Missing required column: device_serial (Serial / IMEI / Barcode).');
  const data = matrix.slice(1).filter((row) => row.some((cell) => clean(cell)));
  if (data.length > MAX_ROWS) throw new Error('A single upload is limited to ' + MAX_ROWS + ' rows.');
  return data.map((cells, index) => {
    const get = (field, fallback = '') => indexes[field] < 0 ? fallback : clean(cells[indexes[field]]);
    return {
      row_number: index + 2,
      device_serial: get('device_serial').toUpperCase(),
      site_code: get('site_code', defaultSite) || defaultSite,
      owner_department: (get('owner_department', 'operations') || 'operations').toLowerCase(),
      stock_state: (get('stock_state', 'available') || 'available').toLowerCase(),
      physical_condition: (get('physical_condition', 'good') || 'good').toLowerCase(),
      functional_condition: (get('functional_condition', 'working') || 'working').toLowerCase(),
    };
  });
}

function validateRows(rows) {
  const counts = new Map();
  rows.forEach((row) => {
    const serial = row.device_serial.toUpperCase();
    counts.set(serial, (counts.get(serial) || 0) + 1);
  });
  return rows.map((row) => {
    const errors = [];
    if (!row.device_serial) errors.push('Serial / IMEI is required');
    if (!row.site_code) errors.push('Site is required');
    if (counts.get(row.device_serial.toUpperCase()) > 1) errors.push('Duplicate Serial / IMEI in this file');
    if (!OWNER_VALUES.includes(row.owner_department)) errors.push('Invalid owner department');
    if (!STOCK_VALUES.includes(row.stock_state)) errors.push('Invalid stock state');
    if (!PHYSICAL_VALUES.includes(row.physical_condition)) errors.push('Invalid physical condition');
    if (!FUNCTIONAL_VALUES.includes(row.functional_condition)) errors.push('Invalid functional condition');
    return { ...row, errors };
  });
}

function downloadTemplate() {
  const content = [
    'device_serial,site_code,owner_department,stock_state,physical_condition,functional_condition',
    'HHD-SERIAL-001,TAURU,operations,available,good,working',
    'HHD-SERIAL-002,TAURU,operations,quarantined,damaged,not_working',
  ].join('\r\n');
  const blob = new Blob([content], { type: 'text/csv;charset=utf-8;' });
  const url = URL.createObjectURL(blob);
  const anchor = document.createElement('a');
  anchor.href = url; anchor.download = 'hhd-opening-stock-template.csv'; anchor.click();
  URL.revokeObjectURL(url);
}

export default function BulkOpeningStockUpload({ site, siteOptions = [], onComplete }) {
  const [rows, setRows] = useState([]);
  const [reason, setReason] = useState('');
  const [fileName, setFileName] = useState('');
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState('');
  const [error, setError] = useState('');
  const [results, setResults] = useState(null);
  const validRows = useMemo(() => rows.filter((row) => row.errors.length === 0), [rows]);
  const invalidRows = rows.length - validRows.length;

  const loadFile = async (file) => {
    if (!file) return;
    setBusy(true); setError(''); setMessage(''); setResults(null);
    try {
      const lower = file.name.toLowerCase();
      const matrix = lower.endsWith('.xlsx') ? await parseXlsx(file)
        : lower.endsWith('.csv') || lower.endsWith('.tsv') || lower.endsWith('.txt')
          ? parseDelimited(await file.text())
          : (() => { throw new Error('Upload an .xlsx, .csv or .tsv file.'); })();
      const parsed = validateRows(normalizeRows(matrix, site));
      setRows(parsed);
      setFileName(file.name);
      setMessage(parsed.length + ' row(s) loaded. Review the preview and correct invalid rows in the source file before processing.');
    } catch (e) {
      setRows([]); setFileName('');
      setError(e.message || 'The upload could not be read.');
    } finally { setBusy(false); }
  };

  const processRows = async () => {
    if (!validRows.length) return setError('There are no valid rows to reconcile.');
    if (!reason.trim()) return setError('Enter a reconciliation reason before processing.');
    setBusy(true); setError(''); setMessage('');
    try {
      const payload = validRows.map(({ errors, row_number, ...row }) => ({ ...row, row_number }));
      const response = await operationsApi.reconcileOpeningPositionsWithResults(payload, reason.trim());
      const details = response?.results || [];
      setResults(details);
      const successCount = Number(response?.succeeded_count || 0);
      const failedCount = Number(response?.failed_count || 0);
      setMessage(successCount + ' HHD(s) reconciled successfully; ' + failedCount + ' row(s) failed. ' + (response?.processed_count || 0) + ' row(s) processed.');
      if (successCount > 0 && onComplete) await onComplete();
    } catch (e) {
      setError(e.message || 'Bulk reconciliation failed.');
    } finally { setBusy(false); }
  };

  const downloadResults = () => {
    if (!results?.length) return;
    const lines = [['row_number','device_serial','site_code','status','message'].join(',')];
    results.forEach((item) => {
      const values = [item.row_number, item.device_serial, item.site_code, item.success ? 'success' : 'failed', item.error || 'Reconciled'];
      lines.push(values.map((value) => '"' + String(value ?? '').replaceAll('"','""') + '"').join(','));
    });
    const blob = new Blob([lines.join('\r\n')], { type: 'text/csv;charset=utf-8;' });
    const url = URL.createObjectURL(blob);
    const anchor = document.createElement('a');
    anchor.href = url; anchor.download = 'hhd-opening-stock-results.csv'; anchor.click();
    URL.revokeObjectURL(url);
  };

  return <section className="ol-bulk-upload">
    <header className="ol-bulk-head">
      <div><h4><FileSpreadsheet size={17}/> Bulk Excel / CSV upload</h4><p>Upload up to {MAX_ROWS.toLocaleString('en-IN')} devices. Each successful row is individually audited.</p></div>
      <button type="button" className="ol-button ol-button-secondary" onClick={downloadTemplate}><Download size={15}/> Download template</button>
    </header>
    <div className="ol-bulk-controls">
      <label className="ol-bulk-file"><Upload size={17}/><span>{busy ? 'Processing…' : fileName || 'Choose Excel / CSV file'}</span><input type="file" accept=".xlsx,.csv,.tsv,.txt" disabled={busy} onChange={(event) => loadFile(event.target.files?.[0])}/></label>
      <label className="ol-field">Reconciliation reason<input value={reason} onChange={(event) => setReason(event.target.value)} placeholder="Opening stock count / site launch reconciliation" maxLength={500}/></label>
    </div>
    {error && <div className="ol-alert ol-alert-error"><AlertTriangle size={15}/>{error}</div>}
    {message && <div className="ol-alert ol-alert-info">{message}</div>}
    {rows.length > 0 && <>
      <div className="ol-bulk-summary"><span><strong>{rows.length}</strong> uploaded</span><span><strong>{validRows.length}</strong> valid</span><span><strong>{invalidRows}</strong> invalid</span><span><strong>{siteOptions.length}</strong> permitted sites in selector</span></div>
      <div className="ol-simple-table"><table><thead><tr><th>File row</th><th>Serial / IMEI</th><th>Site</th><th>Owner</th><th>Stock state</th><th>Physical</th><th>Functional</th><th>Validation</th></tr></thead><tbody>
        {rows.slice(0, 250).map((row) => <tr key={row.row_number + ':' + row.device_serial}><td>{row.row_number}</td><td className="ol-mono">{row.device_serial || '—'}</td><td>{row.site_code || '—'}</td><td>{row.owner_department}</td><td>{row.stock_state}</td><td>{row.physical_condition}</td><td>{row.functional_condition}</td><td>{row.errors.length ? <span className="ol-bulk-invalid"><XCircle size={13}/>{row.errors.join('; ')}</span> : <span className="ol-bulk-valid"><CheckCircle2 size={13}/>Ready</span>}</td></tr>)}
      </tbody></table></div>
      {rows.length > 250 && <p className="ol-form-note">Showing the first 250 rows. All {rows.length} rows are included in validation and processing.</p>}
      <div className="ol-form-actions"><button type="button" className="ol-button ol-button-primary" onClick={processRows} disabled={busy || !validRows.length || !reason.trim()}>Reconcile {validRows.length} valid HHD(s)</button><button type="button" className="ol-button ol-button-secondary" onClick={() => { setRows([]); setResults(null); setFileName(''); setMessage(''); setError(''); }} disabled={busy}>Clear upload</button>{results?.length > 0 && <button type="button" className="ol-button ol-button-secondary" onClick={downloadResults}><Download size={15}/> Download row results</button>}</div>
    </>}
  </section>;
}
