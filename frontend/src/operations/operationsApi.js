const SUPABASE_URL = String(import.meta.env.VITE_SUPABASE_URL || '').replace(/\/$/, '');
const SUPABASE_KEY = import.meta.env.VITE_SUPABASE_PUBLISHABLE_KEY || import.meta.env.VITE_SUPABASE_ANON_KEY || '';
const SESSION_KEY = 'hhd_operations_auth_v1';

const localBusinessDate = () => {
  const date = new Date();
  return [date.getFullYear(), String(date.getMonth() + 1).padStart(2, '0'), String(date.getDate()).padStart(2, '0')].join('-');
};

function config() {
  if (!SUPABASE_URL || !SUPABASE_KEY) {
    throw new Error('Set VITE_SUPABASE_URL and VITE_SUPABASE_PUBLISHABLE_KEY in the frontend environment.');
  }
}

function readSession() {
  try {
    const value = JSON.parse(sessionStorage.getItem(SESSION_KEY) || 'null');
    return value && value.access_token && value.refresh_token ? value : null;
  } catch {
    return null;
  }
}

function saveSession(session) {
  if (!session) sessionStorage.removeItem(SESSION_KEY);
  else sessionStorage.setItem(SESSION_KEY, JSON.stringify(session));
}

async function parseResponse(response) {
  const text = await response.text();
  let data;
  try { data = text ? JSON.parse(text) : {}; } catch { data = { message: text }; }
  if (!response.ok) {
    const details = data?.error?.message || data?.error?.hint || data?.message || data?.msg ||
      data?.error_description || (typeof data?.error === 'string' ? data.error : null) ||
      data?.details || (typeof data === 'string' ? data : null);
    const message = [details, data?.hint && data.hint !== details ? data.hint : null]
      .filter(Boolean).join(' — ') || `Request failed (${response.status} ${response.statusText || ''})`;
    throw new Error(message);
  }
  return data;
}

async function authRequest(path, body) {
  config();
  const response = await fetch(`${SUPABASE_URL}/auth/v1/${path}`, {
    method: 'POST',
    headers: { apikey: SUPABASE_KEY, 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
  });
  return parseResponse(response);
}

export async function signInWithEmail(email, password) {
  const data = await authRequest('token?grant_type=password', { email: email.trim().toLowerCase(), password });
  const session = {
    access_token: data.access_token,
    refresh_token: data.refresh_token,
    token_type: data.token_type,
    expires_at: data.expires_at || Math.floor(Date.now() / 1000) + Number(data.expires_in || 3600),
    user: data.user,
  };
  saveSession(session);
  return session;
}

/** Consume an invite link. Configure the Supabase Invite User email template to redirect
 * to the app with token_hash and type=invite, or use the implicit-flow access token hash.
 */
export async function consumeInviteLink() {
  if (typeof window === 'undefined') return null;
  const query = new URLSearchParams(window.location.search);
  const hash = new URLSearchParams(window.location.hash.replace(/^#/, ''));
  const tokenHash = query.get('token_hash');
  const type = query.get('type') || hash.get('type') || '';
  let session = null;

  if (tokenHash && ['invite', 'recovery', 'signup', 'magiclink'].includes(type)) {
    const verified = await authRequest('verify', { token_hash: tokenHash, type });
    session = {
      access_token: verified.access_token,
      refresh_token: verified.refresh_token,
      token_type: verified.token_type,
      expires_at: verified.expires_at || Math.floor(Date.now() / 1000) + Number(verified.expires_in || 3600),
      user: verified.user,
    };
    saveSession(session);
  } else if (hash.get('access_token') && hash.get('refresh_token')) {
    session = {
      access_token: hash.get('access_token'),
      refresh_token: hash.get('refresh_token'),
      token_type: hash.get('token_type') || 'bearer',
      expires_at: Number(hash.get('expires_at') || 0) || Math.floor(Date.now() / 1000) + Number(hash.get('expires_in') || 3600),
      user: null,
    };
    saveSession(session);
  }

  if (session || tokenHash) {
    const cleanUrl = new URL(window.location.href);
    cleanUrl.searchParams.delete('token_hash');
    cleanUrl.searchParams.delete('type');
    cleanUrl.hash = '';
    window.history.replaceState({}, document.title, cleanUrl.pathname + cleanUrl.search);
  }
  return session ? { session, type: type || 'invite' } : null;
}

export async function requestPasswordReset(email) {
  config();
  const redirect = typeof window !== 'undefined'
    ? `${window.location.origin}${window.location.pathname}?ops-live=1`
    : undefined;
  const suffix = redirect ? `?redirect_to=${encodeURIComponent(redirect)}` : '';
  return authRequest(`recover${suffix}`, { email: email.trim().toLowerCase() });
}

export async function changeAccountPassword(currentPassword, newPassword) {
  if (String(newPassword).length < 6 || String(newPassword).length > 72) {
    throw new Error('Password must contain 6 to 72 characters.');
  }
  const session = readSession();
  const email = session?.user?.email;
  if (!email) throw new Error('Your signed-in email could not be identified. Sign out and sign in again.');
  await signInWithEmail(email, currentPassword);
  return setAccountPassword(newPassword);
}

export async function setAccountPassword(password) {
  config();
  const token = await getAccessToken();
  const response = await fetch(`${SUPABASE_URL}/auth/v1/user`, {
    method: 'PUT',
    headers: { apikey: SUPABASE_KEY, Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ password }),
  });
  const updatedUser = await parseResponse(response);
  const session = readSession();
  if (session) saveSession({ ...session, user: updatedUser });
  return updatedUser;
}

export async function getAccessToken(forceRefresh = false) {
  config();
  const session = readSession();
  if (!session) throw new Error('Sign in is required.');
  const expiresAt = Number(session.expires_at || 0) * 1000;
  if (!forceRefresh && expiresAt - Date.now() > 60_000) return session.access_token;

  const refreshed = await authRequest('token?grant_type=refresh_token', { refresh_token: session.refresh_token });
  const next = {
    access_token: refreshed.access_token,
    refresh_token: refreshed.refresh_token,
    token_type: refreshed.token_type,
    expires_at: refreshed.expires_at || Math.floor(Date.now() / 1000) + Number(refreshed.expires_in || 3600),
    user: refreshed.user || session.user,
  };
  saveSession(next);
  return next.access_token;
}

export async function signOut() {
  const session = readSession();
  try {
    if (session?.access_token && SUPABASE_URL && SUPABASE_KEY) {
      await fetch(`${SUPABASE_URL}/auth/v1/logout`, {
        method: 'POST',
        headers: { apikey: SUPABASE_KEY, Authorization: `Bearer ${session.access_token}` },
      });
    }
  } finally {
    saveSession(null);
  }
}

export function getStoredSession() {
  return readSession();
}

export async function rpc(functionName, args = {}) {
  config();
  const token = await getAccessToken();
  const response = await fetch(`${SUPABASE_URL}/rest/v1/rpc/${encodeURIComponent(functionName)}`, {
    method: 'POST',
    headers: {
      apikey: SUPABASE_KEY,
      Authorization: `Bearer ${token}`,
      'Content-Type': 'application/json',
      Accept: 'application/json',
    },
    body: JSON.stringify(args),
  });
  return parseResponse(response);
}

export async function invoke(functionName, body = {}) {
  config();
  const token = await getAccessToken();
  const response = await fetch(`${SUPABASE_URL}/functions/v1/${encodeURIComponent(functionName)}`, {
    method: 'POST',
    headers: {
      apikey: SUPABASE_KEY,
      Authorization: `Bearer ${token}`,
      'Content-Type': 'application/json',
    },
    body: JSON.stringify(body),
  });
  return parseResponse(response);
}

export const operationsApi = {
  getMyContext: () => rpc('hhd_get_my_context'),
  listSites: () => rpc('hhd_list_sites'),
  getSiteWorkspace: (siteCode) => rpc('hhd_get_site_workspace', { p_site_code: siteCode }),
  getOverviewCurrentHolders: (siteCode) => rpc('hhd_overview_current_holders', { p_site_code: siteCode }),
  listOffrollWorkers: (siteCode) => rpc('hhd_list_offroll_workers', { p_site_code: siteCode }),
  lookupOffrollWorker: (employeeId, siteCode) => rpc('hhd_lookup_offroll_worker', { p_employee_id: employeeId, p_site_code: siteCode }),
  getHrSyncRuns: (limit = 20) => rpc('hhd_get_hr_sync_runs', { p_limit: limit }),
  listEmployees: (siteCode) => rpc('hhd_admin_list_onroll_employees', { p_site_code: siteCode }),
  saveEmployee: (employee) => rpc('hhd_admin_upsert_onroll_employee', {
    p_employee_id: employee.employee_id,
    p_employee_name: employee.employee_name,
    p_site_code: employee.site_code,
    p_designation: employee.designation,
    p_process: employee.process || null,
    p_email: employee.email || null,
    p_status: employee.employment_status || 'active',
  }),
  listRolesAndPermissions: () => rpc('hhd_admin_list_roles_permissions'),
  listUserPermissionOverrides: (userId) => rpc('hhd_admin_list_user_permission_overrides', { p_user_id: userId }),
  setUserPermissionOverride: (userId, permissionCode, siteCode, mode, reason, validUntil = null) => rpc('hhd_admin_set_user_permission_override', {
    p_user_id: userId, p_permission_code: permissionCode, p_site_code: siteCode,
    p_override_mode: mode, p_reason: reason, p_valid_until: validUntil,
  }),
  listUsers: (siteCode = '*') => rpc('hhd_admin_list_users', { p_site_code: siteCode }),
  listAuditEvents: (siteCode = '*', limit = 100) => rpc('hhd_admin_list_audit_events', { p_site_code: siteCode, p_limit: limit }),
  listDeviceMovementsPage: (siteCode, filters, cursor = null, limit = 100) => rpc('hhd_list_device_movement_ledger_page', {
    p_site_code: siteCode,
    p_from_date: filters.fromDate,
    p_to_date: filters.toDate,
    p_event_filter: filters.eventFilter || 'all',
    p_search: filters.search || null,
    p_limit: limit,
    p_before_at: cursor?.at || null,
    p_before_id: cursor?.id || null,
  }),
  exportDeviceMovements: (siteCode, filters) => rpc('hhd_export_device_movement_ledger', {
    p_site_code: siteCode,
    p_from_date: filters.fromDate,
    p_to_date: filters.toDate,
    p_event_filter: filters.eventFilter || 'all',
    p_search: filters.search || null,
  }),
  exportInventoryLedger: (siteCode) => rpc('hhd_export_inventory_ledger', {
    p_site_code: siteCode,
  }),
  createStoRequest: (fromSite, toSite, toDepartment, scans, notes) => rpc('hhd_sto_create_request', {
    p_from_site_code: fromSite, p_to_site_code: toSite, p_to_department: toDepartment,
    p_scans: scans, p_notes: notes || null,
  }),
  approveSto: (stoId, notes) => rpc('hhd_sto_approve', { p_sto_id: stoId, p_approval_notes: notes || null }),
  rejectSto: (stoId, reason) => rpc('hhd_sto_reject', { p_sto_id: stoId, p_rejection_reason: reason }),
  dispatchSto: (stoId, notes) => rpc('hhd_sto_dispatch', { p_sto_id: stoId, p_notes: notes || null }),
  receiveStoDevice: (stoId, scanValue, department, notes) => rpc('hhd_sto_receive_device', {
    p_sto_id: stoId, p_scan_value: scanValue, p_destination_department: department, p_notes: notes || null,
  }),
  listSto: (siteCode, limit = 100) => rpc('hhd_sto_list_v2', { p_site_code: siteCode, p_limit: limit }),
  listProductMaster: (siteCode) => rpc('hhd_inventory_product_list', { p_site_code: siteCode }),
  createProduct: (siteCode, product) => rpc('hhd_inventory_product_create', {
    p_site_code: siteCode, p_product_name: product.product_name, p_product_type: product.product_type,
    p_product_category: product.product_category, p_model: product.model, p_brand: product.brand,
    p_brand_cost: Number(product.brand_cost),
  }),
  listInventory: (siteCode, department) => rpc('hhd_inventory_list', { p_site_code: siteCode, p_owner_department: department }),
  addInventory: (siteCode, department, devices) => rpc('hhd_inventory_add_devices', {
    p_site_code: siteCode, p_owner_department: department, p_devices: devices,
  }),
  createStoTransfer: (fromSite, toSite, fromDepartment, toDepartment, devices, notes) => rpc('hhd_sto_create_transfer', {
    p_from_site_code: fromSite, p_to_site_code: toSite, p_from_department: fromDepartment,
    p_to_department: toDepartment, p_devices: devices, p_notes: notes || null,
  }),
  receiveStoDevices: (stoId, devices, notes) => rpc('hhd_sto_receive_devices', {
    p_sto_id: stoId, p_devices: devices, p_notes: notes || null,
  }),
  listDeviceRequests: (siteCode) => rpc('hhd_device_request_list', { p_site_code: siteCode }),
  createDeviceRequest: (siteCode, quantity, reason) => rpc('hhd_custodian_create_device_request', {
    p_site_code: siteCode, p_quantity: quantity, p_reason: reason,
  }),
  updateDeviceRequest: (requestId, status, notes) => rpc('hhd_device_request_update', {
    p_request_id: requestId, p_status: status, p_notes: notes || null,
  }),
  createRole: (role) => rpc('hhd_admin_create_role', {
    p_role_code: role.role_code,
    p_role_name: role.role_name,
    p_description: role.description || null,
    p_scope_type: role.scope_type || 'assigned_sites',
  }),
  setRolePermission: (grant) => rpc('hhd_admin_set_role_permission', {
    p_role_code: grant.role_code,
    p_permission_code: grant.permission_code,
    p_is_allowed: Boolean(grant.is_allowed),
    p_data_scope: grant.data_scope || 'assigned_sites',
  }),
  assignRole: (userId, roleCode, siteCode) => rpc('hhd_admin_assign_role', {
    p_user_id: userId, p_role_code: roleCode, p_site_code: siteCode,
  }),
  assignRoleSites: (userId, roleCode, siteCodes) => rpc('hhd_admin_assign_role_sites', {
    p_user_id: userId, p_role_code: roleCode, p_site_codes: siteCodes,
  }),
  revokeRole: (userId, roleCode, siteCode, reason) => rpc('hhd_admin_revoke_role', {
    p_user_id: userId, p_role_code: roleCode, p_site_code: siteCode, p_reason: reason,
  }),
  deactivateUser: (userId, reason) => rpc('hhd_admin_deactivate_user', { p_user_id: userId, p_reason: reason }),
  createUser: (user) => invoke('admin-manage-user', {
    action: 'create',
    email: user.email,
    password: user.password,
    login_id: user.login_id,
    employee_id: user.employee_id || null,
    full_name: user.full_name,
    role_code: user.role_code,
    site_code: user.site_code,
    site_codes: user.site_codes || [user.site_code],
    designation: user.designation || null,
    process: user.process || null,
  }),
  updateUser: (user) => invoke('admin-manage-user', {
    action: 'update',
    user_id: user.user_id,
    email: user.email,
    password: user.password || '',
    login_id: user.login_id,
    employee_id: user.employee_id || null,
    full_name: user.full_name,
    designation: user.designation || null,
    process: user.process || null,
  }),
  resetUserPassword: (userId, password) => invoke('admin-manage-user', {
    action: 'reset_password', user_id: userId, password,
  }),
  openCustodySession: (siteCode, shiftCode, workDate) => rpc('hhd_custody_open_session', {
    p_site_code: siteCode, p_shift_code: shiftCode, p_work_date: workDate,
  }),
  collectCustodyDevice: (siteCode, sessionId, scanValue) => rpc('hhd_custodian_collect_device', {
    p_site_code: siteCode, p_session_id: sessionId, p_scan_value: scanValue,
  }),
  listCustodySessionDevices: (sessionId) => rpc('hhd_custody_list_session_devices', { p_session_id: sessionId }),
  getCustodyInventory: (siteCode) => rpc('hhd_custody_inventory_summary', { p_site_code: siteCode }),
  closeCustodySession: (sessionId) => rpc('hhd_custody_close_session', { p_session_id: sessionId }),
  getActiveShifts: (siteCode) => rpc('hhd_get_active_shifts', { p_site_code: siteCode }),
  listSiteShiftSchedules: (siteCode) => rpc('hhd_admin_list_site_shift_schedules', { p_site_code: siteCode }),
  saveSiteShiftSchedule: (siteCode, effectiveFrom, shifts) => rpc('hhd_admin_save_site_shift_schedule', {
    p_site_code: siteCode, p_effective_from: effectiveFrom, p_shifts: shifts,
  }),
  verifyCustodianHhd: (siteCode, scanValue, shiftCode, notes = '') => rpc('hhd_custodian_verify_device', {
    p_site_code: siteCode, p_scan_value: scanValue, p_shift_code: shiftCode || null, p_notes: notes || null,
  }),
  custodianMidShiftSwap: (siteCode, scanValue, toEmployeeId, notes = '') => rpc('hhd_custodian_mid_shift_swap', {
    p_site_code: siteCode, p_scan_value: scanValue, p_to_employee_id: toEmployeeId, p_notes: notes || null,
  }),
  reportCustodianDamage: (siteCode, scanValue, physicalCondition, functionalCondition, category, notes = '') => rpc('hhd_custodian_report_damage', {
    p_site_code: siteCode, p_scan_value: scanValue, p_physical_condition: physicalCondition,
    p_functional_condition: functionalCondition, p_damage_category: category || null, p_notes: notes || null,
  }),
  listShiftCustodyDevices: (siteCode) => rpc('hhd_list_shift_custody_inventory', { p_site_code: siteCode }),
  listCustodyEvents: (siteCode, limit = 200) => rpc('hhd_list_custody_events', { p_site_code: siteCode, p_limit: limit }),
  markSiteItRepaired: (siteCode, scanValue, notes = '') => rpc('hhd_site_it_mark_repaired', {
    p_site_code: siteCode, p_scan_value: scanValue, p_notes: notes || null,
  }),
  createSiteItRepairReturn: (siteCode, scans, notes = '') => rpc('hhd_site_it_create_repair_return', {
    p_site_code: siteCode, p_scans: scans, p_notes: notes || null,
  }),
  getDeviceConditionDashboard: (siteCode, fromDate, toDate, search = '', limit = 300) => rpc('hhd_get_device_condition_dashboard', {
    p_site_code: siteCode, p_from_date: fromDate, p_to_date: toDate,
    p_search: search || null, p_limit: limit,
  }),
  recordHotoTransfer: (row) => rpc('hhd_record_hoto_transfer', {
    p_device_serial: row.device_serial,
    p_offroll_employee_id: row.offroll_employee_id,
    p_shift_code: row.shift_code,
    p_shift_date: row.shift_date || localBusinessDate(),
    p_transaction_type: row.transaction_type || 'handover',
    p_notes: row.notes || null,
    p_physical_condition: row.physical_condition || 'good',
    p_functional_condition: row.functional_condition || 'working',
  }),
  returnHotoToPrimary: (row) => rpc('hhd_return_hoto_to_primary', {
    p_device_serial: row.device_serial,
    p_physical_condition: row.physical_condition,
    p_functional_condition: row.functional_condition,
    p_shift_code: row.shift_code,
    p_shift_date: row.shift_date || new Date().toISOString().slice(0, 10),
    p_notes: row.notes || null,
  }),
  validateHotoWorker: (employeeId, siteCode, action = 'handover') => rpc('hhd_hoto_validate_worker', {
    p_employee_id: employeeId, p_site_code: siteCode, p_action: action,
  }),
  resolveHotoDevice: (scanValue, siteCode, action) => rpc('hhd_hoto_resolve_device', {
    p_scan_value: scanValue, p_site_code: siteCode, p_action: action,
  }),
  recordHotoTransferWithCondition: (row) => rpc('hhd_hoto_record_transfer_with_condition', {
    p_device_serial: row.device_serial,
    p_offroll_employee_id: row.offroll_employee_id,
    p_site_code: row.site_code,
    p_shift_code: row.shift_code,
    p_shift_date: row.shift_date,
    p_transaction_type: row.transaction_type,
    p_notes: row.notes || null,
    p_manual_override: Boolean(row.manual_override),
    p_manual_worker_name: row.manual_worker_name || null,
    p_manual_worker_type: row.manual_worker_type || null,
    p_override_reason: row.override_reason || null,
    p_valinor_id: row.valinor_id || null,
    p_scanned_id: row.scanned_id || null,
    p_physical_condition: row.physical_condition,
    p_functional_condition: row.functional_condition,
    p_physical_condition_detail: row.physical_condition_detail || null,
    p_functional_condition_detail: row.functional_condition_detail || null,
  }),
  takeoverHotoToOperationsWithCondition: (row) => rpc('hhd_hoto_takeover_to_operations_with_condition', {
    p_device_serial: row.device_serial,
    p_site_code: row.site_code,
    p_shift_code: row.shift_code,
    p_shift_date: row.shift_date,
    p_notes: row.notes || null,
    p_physical_condition: row.physical_condition,
    p_functional_condition: row.functional_condition,
    p_physical_condition_detail: row.physical_condition_detail || null,
    p_functional_condition_detail: row.functional_condition_detail || null,
  }),
  updateOperationsCondition: (row) => rpc('hhd_admin_update_operations_condition', {
    p_device_serial: row.device_serial,
    p_site_code: row.site_code,
    p_physical_condition: row.physical_condition,
    p_functional_condition: row.functional_condition,
    p_physical_condition_detail: row.physical_condition_detail || null,
    p_functional_condition_detail: row.functional_condition_detail || null,
    p_reason: row.reason,
  }),
  recordHotoTransferV2: (row) => rpc('hhd_hoto_record_transfer', {
    p_device_serial: row.device_serial,
    p_offroll_employee_id: row.offroll_employee_id,
    p_site_code: row.site_code,
    p_shift_code: row.shift_code,
    p_shift_date: row.shift_date,
    p_transaction_type: row.transaction_type,
    p_notes: row.notes || null,
    p_manual_override: Boolean(row.manual_override),
    p_manual_worker_name: row.manual_worker_name || null,
    p_manual_worker_type: row.manual_worker_type || null,
    p_override_reason: row.override_reason || null,
    p_valinor_id: row.valinor_id || null,
  }),
  takeoverHotoToOperations: (row) => rpc('hhd_hoto_takeover_to_operations', {
    p_device_serial: row.device_serial,
    p_site_code: row.site_code,
    p_shift_code: row.shift_code,
    p_shift_date: row.shift_date,
    p_notes: row.notes || null,
  }),
  listHotoTransactions: (siteCode, limit = 100) => rpc('hhd_list_hoto_transactions', { p_site_code: siteCode, p_limit: limit }),
  getProcessWiseHhdDeployment: (siteCode, filters = {}) => rpc('hhd_process_wise_deployment_report', {
    p_site_code: siteCode, p_from_date: filters.fromDate || null, p_to_date: filters.toDate || null,
    p_shift_code: filters.shift || null, p_department: filters.department || null,
    p_search: filters.search || null,
  }),
  listInventoryReconciliationHistory: (siteCode, search = '') => rpc('hhd_list_inventory_reconciliation_history', { p_site_code: siteCode, p_search: search || null, p_limit: 500 }),
  reconcileOpeningPositions: (rows, reason) => rpc('hhd_admin_reconcile_device_positions', { p_rows: rows, p_reason: reason }),
  reconcileOpeningPosition: (row) => rpc('hhd_admin_reconcile_device_position', {
    p_device_serial: row.device_serial,
    p_site_code: row.site_code,
    p_owner_department: row.owner_department,
    p_stock_state: row.stock_state,
    p_physical_condition: row.physical_condition,
    p_functional_condition: row.functional_condition,
    p_reason: row.reason,
  }),
};
