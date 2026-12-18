# HHD Google Sheets Process Mapping Sync

## What it does
- Reads only the exact tab `Tauru Departments`.
- Uses `Valinor ID` as the unique mapping key.
- Validates blank/duplicate IDs and blank departments before sending anything.
- Sends a full snapshot to Supabase through `hhd_sync_process_mappings`.
- Runs on edits to that tab and performs a full reconciliation every 30 minutes.
- Supabase stores changes in `hhd_process_mapping_history`; deleted source rows are marked inactive, not physically deleted.
- Historical HOTO snapshots are not rewritten by this sync.

## One-time setup
1. Open the Google Sheet that contains the source tab.
2. Select Extensions > Apps Script.
3. Paste the contents of `hhd-process-mapping-sync.gs` into the script editor and save.
4. In Apps Script > Project Settings > Script Properties, add:
   - `HHD_SUPABASE_URL` = `https://taksjvnibcrqiyyplwwb.supabase.co`
   - `HHD_SUPABASE_ANON_KEY` = the project's public anon/publishable API key
   - `HHD_PROCESS_SYNC_TOKEN` = the sync token supplied by the HHD administrator
5. Return to the Sheet and reload it.
6. Use HHD Process Sync > Install / repair automatic sync and approve Google permissions.
7. Use HHD Process Sync > Sync now for the first full sync.
8. Confirm the result shows the expected source row count and no errors.

## Important
- Do not rename the source tab or required headers without changing the script and database validation together.
- Do not add another source tab to this sync.
- Do not expose the sync token in cells, comments, emails or shared documents.
- The 30-minute trigger is a reconciliation fallback; edit-trigger sync is the fast path.
- The source sheet remains authoritative. Supabase is the operational copy.
