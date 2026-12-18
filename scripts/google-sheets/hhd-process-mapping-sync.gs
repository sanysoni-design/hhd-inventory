/**
 * HHD Process Mapping Sync
 * Bound to the source Google Sheet. Reads ONLY "Tauru Departments".
 * Installable edit trigger + 30-minute full reconciliation.
 *
 * Reuses existing HR master Script Properties: SUPABASE_URL, HR_SPREADSHEET_ID, HR_SYNC_SECRET_KEY.
 */

const HHD_SOURCE_TAB = 'Tauru Departments';
const HHD_SYNC_FUNCTION = '/functions/v1/hhd-sync-process-mappings';
const HHD_REQUIRED_HEADERS = ['Valinor ID', 'Department', 'Name', 'Central Status'];

function addHhdProcessSyncMenu_() {
  SpreadsheetApp.getUi()
    .createMenu('HHD Process Sync')
    .addItem('Sync now', 'syncHhdProcessMappings')
    .addItem('Install / repair automatic sync', 'installHhdProcessSync')
    .addItem('View sync status', 'showHhdProcessSyncStatus')
    .addToUi();
}

/**
 * Run once manually from the Sheet after setting Script Properties.
 * Installs an edit trigger and a 30-minute reconciliation trigger.
 */
function installHhdProcessSync() {
  validateHhdScriptProperties_();
  const ss = SpreadsheetApp.openById(PropertiesService.getScriptProperties().getProperty('HR_SPREADSHEET_ID'));
  const triggers = ScriptApp.getProjectTriggers();
  triggers.forEach(t => {
    if (['handleHhdProcessSheetEdit', 'syncHhdProcessMappings', 'addHhdProcessSyncMenu_'].includes(t.getHandlerFunction())) {
      ScriptApp.deleteTrigger(t);
    }
  });
  ScriptApp.newTrigger('addHhdProcessSyncMenu_').forSpreadsheet(ss).onOpen().create();
  ScriptApp.newTrigger('handleHhdProcessSheetEdit').forSpreadsheet(ss).onEdit().create();
  ScriptApp.newTrigger('syncHhdProcessMappings').timeBased().everyMinutes(30).create();
  PropertiesService.getScriptProperties().setProperty('HHD_SYNC_INSTALLATION_ID', ss.getId());
  const message = 'HHD process sync installed. Edits to "' + HHD_SOURCE_TAB + '" sync automatically; full reconciliation runs every 30 minutes.';
  console.log(message);
  return { success: true, message: message, spreadsheet_id: ss.getId() };
}

function handleHhdProcessSheetEdit(e) {
  if (!e || !e.range) return;
  const sheet = e.range.getSheet();
  if (sheet.getName() !== HHD_SOURCE_TAB) return;
  syncHhdProcessMappings();
}

/**
 * Full-sheet sync is intentionally used for both edits and scheduled checks.
 * The database performs an atomic validation/upsert and preserves mapping history.
 */
function syncHhdProcessMappings() {
  const lock = LockService.getScriptLock();
  if (!lock.tryLock(20000)) return;
  try {
    const props = validateHhdScriptProperties_();
    const ss = SpreadsheetApp.openById(props.spreadsheetId);
    const sheet = ss.getSheetByName(HHD_SOURCE_TAB);
    if (!sheet) throw new Error('Required source tab not found: ' + HHD_SOURCE_TAB);

    const values = sheet.getDataRange().getDisplayValues();
    if (values.length < 2) throw new Error('Source tab has no data rows.');
    const headers = values[0].map(v => String(v).trim());
    const indexes = {};
    HHD_REQUIRED_HEADERS.forEach(h => {
      const i = headers.indexOf(h);
      if (i < 0) throw new Error('Missing required column: ' + h);
      indexes[h] = i;
    });

    const seen = new Set();
    const rows = [];
    for (let r = 1; r < values.length; r++) {
      const row = values[r];
      const valinorId = String(row[indexes['Valinor ID']] || '').trim();
      const department = String(row[indexes['Department']] || '').trim();
      const name = String(row[indexes['Name']] || '').trim();
      const centralStatus = String(row[indexes['Central Status']] || '').trim();
      if (!valinorId && !department && !name && !centralStatus) continue;
      if (!valinorId) throw new Error('Blank Valinor ID at sheet row ' + (r + 1));
      if (!department) throw new Error('Blank Department at sheet row ' + (r + 1));
      const normalized = valinorId.toUpperCase();
      if (seen.has(normalized)) throw new Error('Duplicate Valinor ID "' + valinorId + '" at sheet row ' + (r + 1));
      seen.add(normalized);
      rows.push({
        source_tab: HHD_SOURCE_TAB,
        valinor_id: valinorId,
        department: department,
        mapped_name: name || null,
        central_status: centralStatus || null,
        source_row_number: r + 1
      });
    }
    if (!rows.length) throw new Error('No valid mapping rows found.');
    if (rows.length > 2000) throw new Error('Unexpected mapping count: ' + rows.length);

    const response = UrlFetchApp.fetch(props.url + HHD_SYNC_FUNCTION, {
      method: 'post',
      contentType: 'application/json',
      headers: {
        apikey: props.syncKey
      },
      payload: JSON.stringify({ rows: rows }),
      muteHttpExceptions: true
    });
    const status = response.getResponseCode();
    const body = response.getContentText();
    if (status < 200 || status >= 300) {
      throw new Error('Supabase sync failed (' + status + '): ' + body);
    }
    const result = JSON.parse(body);
    PropertiesService.getScriptProperties().setProperties({
      HHD_LAST_SYNC_AT: new Date().toISOString(),
      HHD_LAST_SYNC_RESULT: JSON.stringify(result),
      HHD_LAST_SYNC_ERROR: ''
    });
    console.log(JSON.stringify(result));
    return result;
  } catch (err) {
    PropertiesService.getScriptProperties().setProperties({
      HHD_LAST_SYNC_AT: new Date().toISOString(),
      HHD_LAST_SYNC_ERROR: String(err && err.message ? err.message : err)
    });
    console.error(err);
    throw err;
  } finally {
    lock.releaseLock();
  }
}

function showHhdProcessSyncStatus() {
  const p = PropertiesService.getScriptProperties();
  const message = [
    'Last attempt: ' + (p.getProperty('HHD_LAST_SYNC_AT') || 'Not run'),
    'Last result: ' + (p.getProperty('HHD_LAST_SYNC_RESULT') || 'Not available'),
    'Last error: ' + (p.getProperty('HHD_LAST_SYNC_ERROR') || 'None')
  ].join('\n\n');
  SpreadsheetApp.getUi().alert('HHD Process Sync Status', message, SpreadsheetApp.getUi().ButtonSet.OK);
}

function validateHhdScriptProperties_() {
  const p = PropertiesService.getScriptProperties();
  const url = (p.getProperty('SUPABASE_URL') || '').replace(/\/$/, '');
  const syncKey = p.getProperty('HR_SYNC_SECRET_KEY') || '';
  const spreadsheetId = p.getProperty('HR_SPREADSHEET_ID') || '';
  if (!url || !syncKey || !spreadsheetId) {
    throw new Error('Existing HR master properties are incomplete: SUPABASE_URL, HR_SYNC_SECRET_KEY and HR_SPREADSHEET_ID are required.');
  }
  return { url, syncKey, spreadsheetId };
}
