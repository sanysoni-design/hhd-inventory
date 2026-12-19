const SITE_CODE = "NCR TAURU DC";
const corsHeaders = {
  "Access-Control-Allow-Origin": "https://script.google.com",
  "Access-Control-Allow-Headers": "content-type, x-hhd-report-token",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
function json(data: unknown, status = 200) {
  return new Response(JSON.stringify(data), { status, headers: { ...corsHeaders, "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store" } });
}
function safeEqual(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}
async function fetchRows(baseUrl: string, serviceKey: string, table: string, params: Record<string, string>) {
  const all: any[] = [];
  const pageSize = 1000;
  for (let offset = 0; ; offset += pageSize) {
    const url = new URL(baseUrl + "/rest/v1/" + table);
    for (const [key, value] of Object.entries(params)) url.searchParams.set(key, value);
    url.searchParams.set("limit", String(pageSize));
    url.searchParams.set("offset", String(offset));
    const response = await fetch(url, { headers: { apikey: serviceKey, Authorization: "Bearer " + serviceKey, Accept: "application/json" } });
    if (!response.ok) throw new Error("Supabase read failed for " + table + ": " + response.status);
    const rows = await response.json();
    if (!Array.isArray(rows)) throw new Error("Unexpected response for " + table);
    all.push(...rows);
    if (rows.length < pageSize) break;
  }
  return all;
}
Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: corsHeaders });
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);
  try {
    const expectedToken = Deno.env.get("HHD_DAILY_REPORT_TOKEN") ?? "";
    const suppliedToken = req.headers.get("x-hhd-report-token") ?? "";
    if (expectedToken.length < 32 || !safeEqual(suppliedToken, expectedToken)) return json({ error: "Unauthorized" }, 401);
    const baseUrl = Deno.env.get("SUPABASE_URL") ?? "";
    const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
    if (!baseUrl || !serviceKey) return json({ error: "Server configuration incomplete" }, 500);
    const body = await req.json();
    const businessDate = String(body?.business_date ?? "");
    if (!/^\d{4}-\d{2}-\d{2}$/.test(businessDate)) return json({ error: "business_date must be YYYY-MM-DD" }, 400);
    const nextDate = new Date(Date.parse(businessDate + "T00:00:00Z") + 86400000).toISOString().slice(0, 10);
    const [stockPositions, hotoTransactions, conditionChanges, custodianVerifications, assignments, hotoHistory] = await Promise.all([
      fetchRows(baseUrl, serviceKey, "device_stock_positions", { select: "*", site_code: "eq." + SITE_CODE, order: "device_serial.asc" }),
      fetchRows(baseUrl, serviceKey, "hoto_transactions", { select: "*", site_code: "eq." + SITE_CODE, or: "(shift_business_date.eq." + businessDate + ",and(shift_business_date.is.null,shift_date.eq." + businessDate + "))", order: "performed_at.asc" }),
      fetchRows(baseUrl, serviceKey, "device_condition_history", { select: "*", site_code: "eq." + SITE_CODE, changed_at: "gte." + businessDate + "T00:00:00+05:30", and: "(changed_at.lt." + nextDate + "T00:00:00+05:30)", order: "changed_at.asc" }),
      fetchRows(baseUrl, serviceKey, "hhd_device_verifications", { select: "id,device_serial,site_code,cycle_number,verification_shift_code,verification_business_date,verified_at,metadata", site_code: "eq." + SITE_CODE, order: "verified_at.asc" }),
      fetchRows(baseUrl, serviceKey, "device_assignments", { select: "id,device_serial,employee_id,site_code,status,assigned_at,returned_at,work_date,shift_code,assignment_source,shift_business_date,shift_start_at,shift_end_at", site_code: "eq." + SITE_CODE, order: "assigned_at.asc" }),
      // Full HOTO history is required: a takeover on a later date can close an earlier handover,
      // but it must not close that lifecycle in a report whose cutoff precedes the takeover.
      fetchRows(baseUrl, serviceKey, "hoto_transactions", { select: "*", site_code: "eq." + SITE_CODE, order: "performed_at.asc" }),
    ]);

    // Reconcile by operational business date, not calendar midnight.
    // Shift C may finish after midnight (and HOTO may be completed after the
    // scheduled shift end), while still belonging to the prior business date.
    // A HOTO event is eligible for this report when its shift_business_date
    // (legacy fallback: shift_date) is on or before the requested business date.
    // This preserves historical reports: events assigned to a later business
    // date cannot close a lifecycle in an earlier report.
    const cutoffAt = "end_of_business_date:" + businessDate;
    const eventBusinessDate = (tx: any): string | null => {
      const value = tx.shift_business_date ?? tx.shift_date ?? null;
      return value ? String(value).slice(0, 10) : null;
    };
    const isInReportWindow = (tx: any): boolean => {
      const date = eventBusinessDate(tx);
      return !!date && date <= businessDate;
    };
    const assignmentById = new Map<string, any>(
      assignments.map((assignment: any) => [String(assignment.id), assignment]),
    );
    const takeoversByAssignment = new Map<string, any[]>();
    for (const tx of hotoHistory) {
      if (tx.transaction_type !== "takeover" || !tx.primary_assignment_id) continue;
      const eventAt = Date.parse(tx.performed_at);
      if (!Number.isFinite(eventAt) || !isInReportWindow(tx)) continue;
      const key = String(tx.primary_assignment_id);
      const list = takeoversByAssignment.get(key) ?? [];
      list.push(tx);
      takeoversByAssignment.set(key, list);
    }
    const assignmentLifecycles = hotoHistory
      .filter((tx: any) => {
        const eventAt = Date.parse(tx.performed_at);
        return tx.transaction_type === "handover" && !!tx.primary_assignment_id &&
          Number.isFinite(eventAt) && isInReportWindow(tx);
      })
      .map((handover: any) => {
        const openedAtMs = Date.parse(handover.performed_at);
        const candidates = takeoversByAssignment.get(String(handover.primary_assignment_id)) ?? [];
        // The takeover must close this exact assignment/device/site and occur after its handover.
        const takeover = candidates.find((tx: any) =>
          tx.device_serial === handover.device_serial &&
          tx.site_code === handover.site_code &&
          Date.parse(tx.performed_at) >= openedAtMs
        ) ?? null;
        const assignment = assignmentById.get(String(handover.primary_assignment_id)) ?? {};
        const isOpen = takeover === null;
        return {
          ...assignment,
          id: handover.primary_assignment_id,
          lifecycle_id: handover.primary_assignment_id,
          device_serial: handover.device_serial,
          site_code: handover.site_code,
          assigned_at: handover.performed_at,
          returned_at: takeover?.performed_at ?? null,
          status: isOpen ? "active" : "returned",
          lifecycle_status: isOpen ? "open" : "closed",
          is_open: isOpen,
          handover_transaction_id: handover.id,
          handover_at: handover.performed_at,
          takeover_transaction_id: takeover?.id ?? null,
          takeover_at: takeover?.performed_at ?? null,
          current_assignment_status: assignment.status ?? null,
          current_returned_at: assignment.returned_at ?? null,
        };
      });
    const openAssignmentLifecycles = assignmentLifecycles.filter((row: any) => row.is_open);
    const closedAssignmentLifecycles = assignmentLifecycles.filter((row: any) => !row.is_open);
    // Custodian age is cycle-scoped: a verification from a previous deployment cycle
    // must not clear the current verification requirement.
    const latestVerificationByCycle = new Map<string, string>();
    for (const verification of custodianVerifications) {
      const key = String(verification.device_serial) + "|" + String(verification.cycle_number);
      const prior = latestVerificationByCycle.get(key);
      if (!prior || new Date(verification.verified_at).getTime() > new Date(prior).getTime()) {
        latestVerificationByCycle.set(key, verification.verified_at);
      }
    }
    for (const position of stockPositions) {
      const key = String(position.device_serial) + "|" + String(position.verification_cycle);
      position.last_successful_custodian_scan_at = latestVerificationByCycle.get(key) ?? null;
      position.custodian_verification_pending = !position.last_successful_custodian_scan_at;
      position.custodian_age_anchor_at = position.last_successful_custodian_scan_at ?? position.inventory_received_at ?? null;
      position.custodian_age_anchor_type = position.last_successful_custodian_scan_at
        ? "successful_custodian_scan"
        : position.inventory_received_at ? "inventory_received" : "unknown";
    }

    const serials = [...new Set(stockPositions.map((r: any) => r.device_serial).filter(Boolean))];
    const devicesAtSite = await fetchRows(baseUrl, serviceKey, "devices", { select: "*", Location: "eq." + SITE_CODE, order: "Serial.asc" });
    const existing = new Set(devicesAtSite.map((r: any) => r.Serial));
    const missing = serials.filter((s: string) => !existing.has(s));
    let devicesByPosition: any[] = [];
    if (missing.length) devicesByPosition = await fetchRows(baseUrl, serviceKey, "devices", { select: "*", Serial: "in.(" + missing.map((s: string) => JSON.stringify(s)).join(",") + ")", order: "Serial.asc" });
    const devices = [...devicesAtSite, ...devicesByPosition];
    const productIds = [...new Set(devices.map((d: any) => d.product_id).filter(Boolean))];
    let products: any[] = [];
    if (productIds.length) products = await fetchRows(baseUrl, serviceKey, "hhd_product_master", { select: "*", id: "in.(" + productIds.map((s: string) => JSON.stringify(s)).join(",") + ")" });
    return json({
      site_code: SITE_CODE, business_date: businessDate, generated_at: new Date().toISOString(),
      inventory: devices, stock_positions: stockPositions, products,
      hoto_transactions: hotoTransactions, condition_changes: conditionChanges,
      custodian_verifications: custodianVerifications,
      assignment_lifecycles: assignmentLifecycles,
      open_assignment_lifecycles: openAssignmentLifecycles,
      assignment_rollover: {
        cutoff_at: cutoffAt,
        cutoff_timezone: "operational business date (shift_business_date; legacy fallback shift_date)",
        opened_lifecycles: assignmentLifecycles.length,
        closed_lifecycles: closedAssignmentLifecycles.length,
        open_lifecycles: openAssignmentLifecycles.length,
        rollover_count: openAssignmentLifecycles.length,
      },
      counts: {
        inventory_devices: devices.length,
        stock_positions: stockPositions.length,
        hoto_transactions: hotoTransactions.length,
        condition_changes: conditionChanges.length,
        custodian_verifications: custodianVerifications.length,
        assignment_lifecycles: assignmentLifecycles.length,
        open_assignment_lifecycles: openAssignmentLifecycles.length,
        closed_assignment_lifecycles: closedAssignmentLifecycles.length,
        rollover_count: openAssignmentLifecycles.length
      }
    });
  } catch (error) {
    console.error("hhd-daily-report-feed failed", error);
    return json({ error: "Report data request failed" }, 500);
  }
});