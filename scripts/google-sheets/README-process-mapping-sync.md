# HHD Google Sheets Process Mapping Sync

## What it does
- Reads only the exact source tab `Tauru Departments` from the existing HR master spreadsheet.
- Uses `Valinor ID` as the unique mapping key.
- Validates blank/duplicate IDs and blank departments before sending anything.
- Sends the full source snapshot to the `hhd-sync-process-mappings` Supabase Edge Function.
- Runs immediately on edits to that tab and performs full reconciliation every 30 minutes.
- Supabase records process/name/status changes in `hhd_process_mapping_history`; removed rows are marked inactive, not physically deleted.
- Historical HOTO snapshots are not rewritten by synchronization.

## Reuses existing HR master Script Properties
No duplicate Supabase URL, anon key, or new process token is required. The script reads these existing properties:
- `SUPABASE_URL`
- `HR_SPREADSHEET_ID`
- `HR_SYNC_SECRET_KEY`

The secret key must be the existing dedicated Supabase secret key configured for `withSupabase({ auth: 'secret:hr_sync' })`. Do not substitute the service-role key, anon key, or an unrelated secret. The endpoint is derived from `SUPABASE_URL` as `/functions/v1/hhd-sync-process-mappings`.

## One-time setup
1. Open the existing HR master Google Spreadsheet identified by `HR_SPREADSHEET_ID`.
2. Select Extensions > Apps Script (the same Apps Script project that already runs HR master sync).
3. Add the contents of `hhd-process-mapping-sync.gs` as a new script file, or paste its functions into the existing project. Do not replace the existing HR sync code.
4. Save the project.
5. In Apps Script > Project Settings > Script Properties, verify the three existing properties above. Do not create duplicate `HHD_SUPABASE_*` properties.
6. Reload the spreadsheet.
7. Run `installHhdProcessSync` once from the Apps Script editor and approve permissions. This creates a separate on-open menu trigger, an edit trigger, and a 30-minute reconciliation trigger without overriding the existing HR sync `onOpen` function.
8. Return to the spreadsheet and select HHD Process Sync > Sync now.
9. Select HHD Process Sync > View sync status and verify 1,002 source rows were received and there are no errors.

## Important
- Do not rename the source tab or required headers without changing the script and database validation together.
- This sync reads only `Tauru Departments`; it does not read or modify `GC-TL Data`.
- The 30-minute trigger is a reconciliation fallback; the edit-trigger is the fast path.
- The source sheet remains authoritative. Supabase is the operational copy.
- If the spreadsheet is edited by formulas or external API writes, those edits may not fire an Apps Script edit trigger; the 30-minute reconciliation catches them.
