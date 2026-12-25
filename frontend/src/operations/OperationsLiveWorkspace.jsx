import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import {
  Activity, AlertTriangle, ArrowLeftRight, BadgeCheck, Boxes, Building2, CheckCircle2,
  ChevronRight, Clock3, Download, FileClock, LayoutDashboard, LockKeyhole,
  LogOut, Menu, Package, RefreshCw, ScanLine, Search, ShieldCheck, Smartphone,
  Users, UserRoundPlus, Wrench, X,
} from 'lucide-react';
import {
  changeAccountPassword, consumeInviteLink, getStoredSession, operationsApi, requestPasswordReset,
  setAccountPassword, signInWithEmail, signOut,
} from './operationsApi.js';
import './operations-live.css';
import HotoWizard from './HotoWizard.jsx';
import CustodyWorkspace from './CustodyWorkspace.jsx';
import ShiftAdminWorkspace from './ShiftAdminWorkspace.jsx';
import StockControlWorkspace from './StockControlWorkspace.jsx';
import ProcessWiseDeploymentReport from './ProcessWiseDeploymentReport.jsx';
import ReportDateFilter, { getReportDateRange } from './ReportDateFilter.jsx';

const fmt = (v) => v == null ? '—' : new Intl.NumberFormat('en-IN').format(Number(v) || 0);
const when = (v) => v ? new Date(v).toLocaleString('en-IN') : '—';
const human = (v) => String(v || '').replaceAll('_', ' ').replace(/\b\w/g, (m) => m.toUpperCase());
const code = (v) => String(v || '').toUpperCase();
const kolkataDateKey = (date = new Date()) => new Intl.DateTimeFormat('en-CA', { timeZone: 'Asia/Kolkata', year: 'numeric', month: '2-digit', day: '2-digit' }).format(date);
const shiftDateKey = (dateKey, days) => {
  const [y,m,d] = String(dateKey).split('-').map(Number);
  const value = new Date(Date.UTC(y, m - 1, d + days));
  return value.toISOString().slice(0, 10);
};

function Button({ children, onClick, disabled, tone = 'primary', type = 'button' }) {
  return <button type={type} className={`ol-button ol-button-${tone}`} onClick={onClick} disabled={disabled}>{children}</button>;
}
function Field({ label, children, hint }) {
  return <label className="ol-field"><span>{label}</span>{children}{hint && <small>{hint}</small>}</label>;
}
function Panel({ title, subtitle, action, children, className = '' }) {
  return <section className={`ol-panel ${className}`}><header className="ol-panel-head"><div><h3>{title}</h3>{subtitle && <p>{subtitle}</p>}</div>{action}</header>{children}</section>;
}

const ROLE_LABELS = {
  site_lead: 'Site Lead',
  assigned_employee: 'Custodian',
  operations_spoc: 'Asset Manager',
};
const roleName = (value) => ROLE_LABELS[value] || human(value);
const roleLabel = (role) => ROLE_LABELS[role?.role_code] || role?.role_name || roleName(role?.role_code);

function ScanInput({ value, onChange, placeholder = 'Scan barcode or type value', required = false, listId, listOptions = [] }) {
  const [cameraOpen, setCameraOpen] = useState(false);
  const [cameraError, setCameraError] = useState('');
  const videoRef = useRef(null);
  const onChangeRef = useRef(onChange);
  onChangeRef.current = onChange;

  useEffect(() => {
    if (!cameraOpen) return undefined;
    let active = true;
    let stream = null;
    let frame = null;

    const close = () => {
      if (frame) cancelAnimationFrame(frame);
      if (stream) stream.getTracks().forEach((track) => track.stop());
      if (videoRef.current) videoRef.current.srcObject = null;
    };

    const start = async () => {
      try {
        if (!('BarcodeDetector' in window)) throw new Error('Camera scanning is not supported in this browser. Use a USB/Bluetooth barcode scanner or type the value.');
        if (!navigator.mediaDevices?.getUserMedia) throw new Error('Camera access requires a secure HTTPS connection.');
        const detector = new window.BarcodeDetector({
          formats: ['code_128', 'code_39', 'ean_13', 'ean_8', 'qr_code', 'upc_a', 'upc_e', 'itf'],
        });
        stream = await navigator.mediaDevices.getUserMedia({ video: { facingMode: { ideal: 'environment' } } });
        if (!active) { stream.getTracks().forEach((track) => track.stop()); return; }
        if (videoRef.current) {
          videoRef.current.srcObject = stream;
          await videoRef.current.play();
        }
        const scan = async () => {
          if (!active || !videoRef.current) return;
          try {
            const found = await detector.detect(videoRef.current);
            if (found?.length && found[0]?.rawValue) {
              onChangeRef.current(found[0].rawValue);
              setCameraOpen(false);
              return;
            }
          } catch (scanError) {
            setCameraError(scanError.message || 'Unable to read this barcode.');
          }
          if (active) frame = requestAnimationFrame(scan);
        };
        scan();
      } catch (scanError) {
        setCameraError(scanError.message || 'Camera could not be started.');
        setCameraOpen(false);
      }
    };

    start();
    return () => { active = false; close(); };
  }, [cameraOpen]);

  return (
    <div className="ol-scan-control">
      <div className="ol-scan-input-wrap">
        <input value={value} onChange={(e) => onChange(e.target.value)} placeholder={placeholder}
          autoComplete="off" required={required} list={listId}/>
        <button type="button" className="ol-scan-camera-btn" onClick={() => { setCameraError(''); setCameraOpen((v) => !v); }}
          title={cameraOpen ? 'Close camera scanner' : 'Open camera scanner'}><ScanLine size={17}/></button>
      </div>
      {listId && <datalist id={listId}>{listOptions.map((option) => <option key={option.value} value={option.value}>{option.label}</option>)}</datalist>}
      {cameraOpen && <div className="ol-camera-panel"><video ref={videoRef} muted playsInline/><small>Align the barcode inside the camera frame</small><button type="button" onClick={() => setCameraOpen(false)}>Close scanner</button></div>}
      {cameraError && <small className="ol-scan-error">{cameraError}</small>}
    </div>
  );
}

function Pill({ children, tone = 'neutral' }) { return <span className={`ol-pill ol-pill-${tone}`}>{children}</span>; }
function Metric({ title, value, note, icon: Icon, tone = 'blue' }) {
  return <div className="ol-metric"><div className={`ol-metric-icon ol-metric-${tone}`}><Icon size={18}/></div><span>{title}</span><strong>{value}</strong><small>{note}</small></div>;
}
function Empty({ title, detail }) { return <div className="ol-empty"><Package size={25}/><strong>{title}</strong><span>{detail}</span></div>; }

export default function OperationsLiveWorkspace() {
  const [session, setSession] = useState(() => getStoredSession());
  const [context, setContext] = useState(null);
  const [sites, setSites] = useState([]);
  const [site, setSite] = useState('');
  const [page, setPage] = useState('overview');
  const [workspace, setWorkspace] = useState(null);
  const [employees, setEmployees] = useState([]);
  const [offrollWorkers, setOffrollWorkers] = useState([]);
  const [conditionDashboard, setConditionDashboard] = useState(null);
  const [conditionLoading, setConditionLoading] = useState(false);
  const [conditionRange, setConditionRange] = useState('56');
  const [conditionSearch, setConditionSearch] = useState('');
  const [users, setUsers] = useState([]);
  const [roleData, setRoleData] = useState({ roles: [], permissions: [], role_permissions: [] });
  const [hrRuns, setHrRuns] = useState([]);
  const [auditRows, setAuditRows] = useState([]);
  const [movementRows, setMovementRows] = useState([]);
  const [movementDatePreset, setMovementDatePreset] = useState('7d');
  const [movementFromDate, setMovementFromDate] = useState(() => shiftDateKey(kolkataDateKey(), -6));
  const [movementToDate, setMovementToDate] = useState(() => kolkataDateKey());
  const [movementEventFilter, setMovementEventFilter] = useState('all');
  const [movementSearch, setMovementSearch] = useState('');
  const [movementAppliedSearch, setMovementAppliedSearch] = useState('');
  const movementCursorRef = useRef(null);
  const [movementHasMore, setMovementHasMore] = useState(false);
  const [movementLoading, setMovementLoading] = useState(false);
  const [hotoReportRows, setHotoReportRows] = useState([]);
  const [hotoReportLoading, setHotoReportLoading] = useState(false);
  const [hotoReportDateRange, setHotoReportDateRange] = useState(() => getReportDateRange('today'));
  const [hotoReportShift, setHotoReportShift] = useState('all');
  const [hotoReportEventFilter, setHotoReportEventFilter] = useState('all');
  const [defaulterPeriod, setDefaulterPeriod] = useState('weekly');
  const [hotoReportSearch, setHotoReportSearch] = useState('');
  const [hotoHistoryPage, setHotoHistoryPage] = useState(1);
  const [hotoSummaryPage, setHotoSummaryPage] = useState(1);
  const [holderRows, setHolderRows] = useState([]);
  const [holderRegisterSite, setHolderRegisterSite] = useState('');
  const [holderDateRange, setHolderDateRange] = useState(() => getReportDateRange('today'));
  const [holderTypeFilter, setHolderTypeFilter] = useState('all');
  const [stoRows, setStoRows] = useState([]);
  const [stoScans, setStoScans] = useState([]);
  const [stoForm, setStoForm] = useState({ to_site_code: '', to_department: 'it', scan_value: '', notes: '' });
  const [stoReceiveForm, setStoReceiveForm] = useState({ sto_id: '', scan_value: '', department: 'operations', notes: '' });
  const [editingUser, setEditingUser] = useState(null);
  const [editUserForm, setEditUserForm] = useState({ user_id: '', full_name: '', email: '', login_id: '', employee_id: '', designation: '', process: '', password: '' });
  const [passwordForm, setPasswordForm] = useState({ current: '', next: '', confirm: '' });
  const [forgotPasswordSent, setForgotPasswordSent] = useState(false);

  const [busy, setBusy] = useState(false);
  const [initializing, setInitializing] = useState(true);
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');
  const [loginForm, setLoginForm] = useState({ email: '', password: '' });
  const [creatingUserPassword, setCreatingUserPassword] = useState('');
  const [creatingUserPasswordConfirm, setCreatingUserPasswordConfirm] = useState('');
  const [inviteMode, setInviteMode] = useState(false);
  const [invitePassword, setInvitePassword] = useState('');
  const [invitePasswordConfirm, setInvitePasswordConfirm] = useState('');
  const [search, setSearch] = useState('');
  const [userForm, setUserForm] = useState({ email: '', login_id: '', employee_id: '', full_name: '', role_code: 'assigned_employee', site_code: '', site_codes: [], designation: 'Lead', process: '', password: '' });
  const [roleForm, setRoleForm] = useState({ role_name: '', role_code: '', description: '', scope_type: 'assigned_sites' });
  const [selectedRole, setSelectedRole] = useState('site_lead');
  const [permissionTab, setPermissionTab] = useState('roles');
  const [permissionUser, setPermissionUser] = useState('');
  const [permissionSite, setPermissionSite] = useState('*');
  const [userOverrides, setUserOverrides] = useState([]);
  const [overrideLoading, setOverrideLoading] = useState(false);

  const [roleAssignmentForm, setRoleAssignmentForm] = useState({ user_id: '', role_code: 'assigned_employee', site_code: '', site_codes: [] });
  const [employeeForm, setEmployeeForm] = useState({ employee_id: '', employee_name: '', site_code: '', designation: 'Lead', process: '', email: '', employment_status: 'active' });
  const [reconcileForm, setReconcileForm] = useState({ device_serial: '', site_code: '', owner_department: 'operations', stock_state: 'available', physical_condition: 'good', functional_condition: 'working', reason: '' });
  const [reconciliationHistory, setReconciliationHistory] = useState([]);
  const [reconciliationHistorySearch, setReconciliationHistorySearch] = useState('');
  const [reconciliationHistoryLoading, setReconciliationHistoryLoading] = useState(false);
  const [conditionForm, setConditionForm] = useState({ device_serial: '', site_code: '', physical_condition: 'good', functional_condition: 'working', physical_condition_detail: '', functional_condition_detail: '', reason: '' });

  const profile = context?.user || null;
  const roleAssignments = context?.role_assignments || [];
  const permissionRows = context?.permissions || [];
  const currentRoles = roleAssignments.filter((r) => r.site_code === '*' || r.site_code === site);
  const primaryRole = currentRoles[0]?.role_code || '';
  const can = useCallback((moduleCode, actionCode) => permissionRows.some((p) => p.module_code === moduleCode && p.action_code === actionCode && (p.site_code === '*' || p.site_code === site)), [permissionRows, site]);
  const isAdmin = currentRoles.some((r) => r.role_code === 'admin');
  const siteOptions = sites.map((s) => s.site_code);
  const selectedRoleGrants = useMemo(() => Object.fromEntries(roleData.role_permissions.filter((g) => g.role_code === selectedRole).map((g) => [g.permission_code, g])), [roleData, selectedRole]);
  const selectedPermissionUser = users.find((u) => u.user_id === permissionUser);
  const selectedPermissionRoles = (selectedPermissionUser?.roles || []).filter((r) => permissionSite === '*' || r.site_code === '*' || r.site_code === permissionSite);
  const latestSuccessfulHrRun = hrRuns.find((run) => run.status === 'success') || null;

  const flash = (message, kind = 'success') => {
    if (kind === 'error') setError(message); else { setError(''); setNotice(message); }
  };

  const loadContext = useCallback(async () => {
    setBusy(true);
    setError('');
    try {
      const [me, siteList] = await Promise.all([operationsApi.getMyContext(), operationsApi.listSites()]);
      setContext(me);
      setSites(Array.isArray(siteList) ? siteList : []);
      const preferred = me.role_assignments?.find((r) => r.site_code !== '*')?.site_code || siteList?.[0]?.site_code || '';
      setSite((current) => current || preferred);
      setInviteMode(false);
    } catch (e) {
      setError(e.message || 'Unable to load application profile.');
      setContext(null);
    } finally {
      setBusy(false);
      setInitializing(false);
    }
  }, []);

  useEffect(() => {
    let alive = true;
    (async () => {
      try {
        const invite = await consumeInviteLink();
        if (!alive) return;
        if (invite) {
          setSession(invite.session);
          setInviteMode(true);
        } else if (getStoredSession()) {
          setSession(getStoredSession());
        }
      } catch (e) {
        if (alive) setError(e.message || 'Password link verification failed.');
      } finally {
        if (alive) setInitializing(false);
      }
    })();
    return () => { alive = false; };
  }, []);

  useEffect(() => {
    if (session && !inviteMode && !context) loadContext();
  }, [session, inviteMode, context, loadContext]);

  const loadSiteData = useCallback(async (siteCode) => {
    if (!context || !siteCode) return;
    setBusy(true);
    setError('');
    const safe = async (fn, fallback) => { try { return await fn(); } catch (e) { return fallback; } };
    try {
      const ws = await safe(() => operationsApi.getSiteWorkspace(siteCode), null);
      setWorkspace(ws);
      if (can('admin_employees', 'view')) {
        const emp = await safe(() => operationsApi.listEmployees(siteCode), []);
        setEmployees(Array.isArray(emp) ? emp : []);
      } else setEmployees([]);
      if (can('hoto', 'view') || can('hoto', 'create') || can('hoto', 'acknowledge') || can('hoto', 'swap')) {
        const workers = await safe(() => operationsApi.listOffrollWorkers(siteCode), []);
        setOffrollWorkers(Array.isArray(workers) ? workers : []);
      } else setOffrollWorkers([]);
      if (isAdmin || can('admin_users', 'view')) {
        const u = await safe(() => operationsApi.listUsers(isAdmin ? '*' : siteCode), []);
        setUsers(Array.isArray(u) ? u : []);
      } else setUsers([]);
      if (isAdmin || can('admin_roles', 'view')) {
        const r = await safe(() => operationsApi.listRolesAndPermissions(), { roles: [], permissions: [], role_permissions: [] });
        setRoleData(r || { roles: [], permissions: [], role_permissions: [] });
      }
      if (isAdmin || can('offroll_workers', 'sync')) {
        const runs = await safe(() => operationsApi.getHrSyncRuns(20), []);
        setHrRuns(Array.isArray(runs) ? runs : []);
      }
      if (isAdmin || can('admin_audit', 'view')) {
        const audit = await safe(() => operationsApi.listAuditEvents(isAdmin ? '*' : siteCode, 150), []);
        setAuditRows(Array.isArray(audit) ? audit : []);
      } else setAuditRows([]);
      // IMEI ledger is loaded on demand with its own date filters and cursor pagination.
      if (can('inventory', 'view')) {
        const holders = await safe(() => operationsApi.getOverviewCurrentHolders(siteCode), []);
        setHolderRows(Array.isArray(holders) ? holders : []);
      } else setHolderRows([]);
      if (can('sto', 'view') || can('sto', 'receive') || can('sto', 'dispatch') || can('sto', 'create') || can('sto', 'approve')) {
        const sto = await safe(() => operationsApi.listSto(siteCode, 100), []);
        setStoRows(Array.isArray(sto) ? sto : []);
      } else setStoRows([]);
    } catch (e) {
      setError(e.message || 'Unable to load site workspace.');
    } finally {
      setBusy(false);
    }
  }, [context, can, isAdmin]);

  const loadMovementPage = useCallback(async ({ append = false } = {}) => {
    if (!context || !site || !(can('inventory', 'view') || can('admin_audit', 'view'))) return;
    if (!movementFromDate || !movementToDate || movementFromDate > movementToDate) {
      flash('Select a valid movement ledger date range.', 'error');
      return;
    }
    setMovementLoading(true);
    try {
      const cursor = append ? movementCursorRef.current : null;
      if (!append) movementCursorRef.current = null;
      const result = await operationsApi.listDeviceMovementsPage(site, {
        fromDate: movementFromDate,
        toDate: movementToDate,
        eventFilter: movementEventFilter,
        search: movementAppliedSearch,
      }, cursor, 100);
      const rows = Array.isArray(result?.rows) ? result.rows : [];
      setMovementRows((current) => append ? [...current, ...rows] : rows);
      setMovementHasMore(Boolean(result?.has_more));
      movementCursorRef.current = result?.has_more && result?.next_cursor_at && result?.next_cursor_id
        ? { at: result.next_cursor_at, id: result.next_cursor_id } : null;
    } catch (e) {
      flash(e.message || 'Unable to load movement ledger.', 'error');
      if (!append) setMovementRows([]);
    } finally {
      setMovementLoading(false);
    }
  }, [context, site, can, movementFromDate, movementToDate, movementEventFilter, movementAppliedSearch]);

  const loadConditionDashboard = useCallback(async () => {
    if (!context || !site || !can('inventory', 'condition_history')) return;
    setConditionLoading(true);
    const now = new Date();
    const localDate = (value) => new Date(value.getTime() - value.getTimezoneOffset() * 60000).toISOString().slice(0, 10);    const toDate = localDate(now);    const days = Math.max(7, Number(conditionRange) || 56);    const fromDate = localDate(new Date(now.getTime() - (days - 1) * 86400000));    try {
      const result = await operationsApi.getDeviceConditionDashboard(site, fromDate, toDate, conditionSearch, 500);
      setConditionDashboard(result || null);
    } catch (e) {
      flash(e.message || 'Condition history could not be loaded.', 'error');
    } finally {
      setConditionLoading(false);
    }
  }, [context, site, can, conditionRange, conditionSearch]);

  useEffect(() => { if (context && site) loadSiteData(site); }, [context, site, loadSiteData]);
  useEffect(() => { if (page === 'condition-dashboard') loadConditionDashboard(); }, [page, loadConditionDashboard]);
  useEffect(() => { if (page === 'reconcile') loadReconciliationHistory(); }, [page, site]);
  useEffect(() => {
    if (page === 'movement') loadMovementPage({ append: false });
  }, [page, site, movementFromDate, movementToDate, movementEventFilter, loadMovementPage]);

  const loadHotoDeploymentReport = useCallback(async () => {
    if (!site || !can('hoto', 'view')) return;
    setHotoReportLoading(true);
    try {
      const rows = await operationsApi.listHotoTransactions(site, 5000);
      setHotoReportRows(Array.isArray(rows) ? rows : []);
    } catch (e) {
      flash(e.message || 'Shift-wise deployment report could not be loaded.', 'error');
    } finally {
      setHotoReportLoading(false);
    }
  }, [site, can]);

  useEffect(() => {
    if (page === 'hoto-report' || page === 'overview') loadHotoDeploymentReport();
  }, [page, loadHotoDeploymentReport]);

  const login = async (e) => {
    e.preventDefault();
    setBusy(true); setError('');
    try {
      const s = await signInWithEmail(loginForm.email, loginForm.password);
      setSession(s);
      setNotice('Signed in. Loading role and site permissions…');
    } catch (e2) { setError(e2.message || 'Sign in failed.'); }
    finally { setBusy(false); }
  };

  const completeInvite = async (e) => {
    e.preventDefault();
    setBusy(true); setError('');
    try {
      if (invitePassword.length < 6) throw new Error('Use a password with at least 6 characters.');
      if (invitePassword !== invitePasswordConfirm) throw new Error('Passwords do not match.');
      await setAccountPassword(invitePassword);
      setInviteMode(false);
      setInvitePassword(''); setInvitePasswordConfirm('');
      await loadContext();
      setNotice('Password set successfully. You can now sign in.');
    } catch (e2) { setError(e2.message || 'Unable to set password.'); }
    finally { setBusy(false); }
  };

  const forgotPassword = async () => {
    if (!loginForm.email.trim()) return flash('Enter your work email first.', 'error');
    try {
      setBusy(true);
      await requestPasswordReset(loginForm.email);
      setForgotPasswordSent(true);
      flash('If the account exists, a password reset link has been sent to its registered email address.');
    } catch (e) { flash(e.message || 'Password recovery could not be requested.', 'error'); }
    finally { setBusy(false); }
  };

  const savePasswordChange = async (e) => {
    e.preventDefault();
    if (passwordForm.next.length < 6 || passwordForm.next.length > 72) return flash('New password must contain 6 to 72 characters.', 'error');
    if (passwordForm.next !== passwordForm.confirm) return flash('New passwords do not match.', 'error');
    try {
      setBusy(true);
      await changeAccountPassword(passwordForm.current, passwordForm.next);
      setPasswordForm({ current: '', next: '', confirm: '' });
      flash('Password changed successfully.');
    } catch (e2) { flash(e2.message || 'Password change failed.', 'error'); }
    finally { setBusy(false); }
  };

  const startEditUser = (user) => {
    setEditingUser(user.user_id);
    setEditUserForm({
      user_id: user.user_id, full_name: user.full_name || '', email: user.email || '',
      login_id: user.login_id || '', employee_id: user.employee_id || '',
      designation: user.designation || '', process: user.process || '',
      password: '', password_confirm: '',
    });
  };

  const saveUserChanges = async (e) => {
    e.preventDefault();
    if (editUserForm.password && editUserForm.password.length < 6) return flash('Password must contain at least 6 characters.', 'error');
    if (editUserForm.password !== editUserForm.password_confirm) return flash('Password fields do not match.', 'error');
    try {
      setBusy(true);
      await operationsApi.updateUser(editUserForm);
      setEditingUser(null);
      flash(`Account updated for ${editUserForm.full_name}. ${editUserForm.password ? 'Password reset too.' : ''}`);
      await loadSiteData(site);
    } catch (e2) { flash(e2.message || 'Account update failed.', 'error'); }
    finally { setBusy(false); }
  };

  const logout = async () => {
    await signOut();
    setSession(null); setContext(null); setWorkspace(null); setPage('overview');
    setNotice('Signed out.'); setError('');
  };

  const refresh = () => loadSiteData(site);

  const createUser = async (e) => {
    e.preventDefault();
    try {
      if (userForm.password.length < 6 || userForm.password.length > 72) throw new Error('Initial password must contain 6 to 72 characters.');
      if (userForm.password !== creatingUserPasswordConfirm) throw new Error('Initial password fields do not match.');
      const siteCodes = userForm.site_codes.length ? userForm.site_codes : [userForm.site_code || site];
      await operationsApi.createUser({ ...userForm, site_codes: siteCodes, site_code: siteCodes[0] });
      flash(`Account created for ${userForm.full_name}. No email was sent.`);
      setUserForm((x) => ({ ...x, email: '', login_id: '', employee_id: '', full_name: '', process: '', password: '', site_codes: [] }));
      setCreatingUserPasswordConfirm('');
      await loadSiteData(site);
    } catch (e2) { flash(e2.message || 'User account creation failed.', 'error'); }
  };

  const assignAdditionalRole = async (e) => {
    e.preventDefault();
    try {
      const siteCodes = roleAssignmentForm.site_codes.length ? roleAssignmentForm.site_codes : [roleAssignmentForm.site_code || site];
      await operationsApi.assignRoleSites(roleAssignmentForm.user_id, roleAssignmentForm.role_code, siteCodes);
      flash('Role assignment saved for the selected site(s).');
      await loadSiteData(site);
    } catch (e2) { flash(e2.message || 'Role assignment failed.', 'error'); }
  };

  const deactivateAccount = async (userId, userName) => {
    const reason = window.prompt(`Reason for deactivating ${userName}:`, 'Employment / access change');
    if (!reason || !reason.trim()) return;
    try {
      await operationsApi.deactivateUser(userId, reason.trim());
      flash(`Account deactivated for ${userName}.`);
      await loadSiteData(site);
    } catch (e2) { flash(e2.message || 'Account deactivation failed.', 'error'); }
  };

  const revokeUserRole = async (userId, roleCode, siteCode, userName) => {
    const reason = window.prompt(`Reason for removing ${human(roleCode)} at ${siteCode} from ${userName}:`, 'Role / site access change');
    if (!reason || !reason.trim()) return;
    try {
      await operationsApi.revokeRole(userId, roleCode, siteCode, reason.trim());
      flash(`${human(roleCode)} access removed for ${userName} at ${siteCode}.`);
      await loadSiteData(site);
    } catch (e2) { flash(e2.message || 'Role removal failed.', 'error'); }
  };

  const createRole = async (e) => {
    e.preventDefault();
    try {
      const result = await operationsApi.createRole(roleForm);
      flash(`Role ${result.role_name} created.`);
      setRoleForm({ role_name: '', role_code: '', description: '', scope_type: 'assigned_sites' });
      const data = await operationsApi.listRolesAndPermissions();
      setRoleData(data); setSelectedRole(result.role_code);
    } catch (e2) { flash(e2.message || 'Role creation failed.', 'error'); }
  };


  const loadUserOverrides = async (userId) => {
    if (!userId) { setUserOverrides([]); return; }
    setOverrideLoading(true);
    try {
      const rows = await operationsApi.listUserPermissionOverrides(userId);
      setUserOverrides(Array.isArray(rows) ? rows : []);
    } catch (e) { flash(e.message || 'Unable to load user overrides.', 'error'); }
    finally { setOverrideLoading(false); }
  };

  const saveUserOverride = async (permissionCode, mode) => {
    if (!permissionUser) return flash('Select a user first.', 'error');
    // Keep the audit trail without interrupting the admin with a reason prompt.
    const auditReason = 'Updated through User Access permission tiles';
    try {
      await operationsApi.setUserPermissionOverride(permissionUser, permissionCode, permissionSite, mode, auditReason);
      await loadUserOverrides(permissionUser);
      flash('User-level permission updated.');
    } catch (e) { flash(e.message || 'User permission update failed.', 'error'); }
  };

  const savePermission = async (grant, isAllowed, scope) => {
    try {
      await operationsApi.setRolePermission({ role_code: selectedRole, permission_code: grant.permission_code, is_allowed: isAllowed, data_scope: scope || grant.data_scope || 'assigned_sites' });
      const data = await operationsApi.listRolesAndPermissions();
      setRoleData(data);
      flash(`${grant.permission_code} updated for ${selectedRole}.`);
    } catch (e) { flash(e.message || 'Permission update failed.', 'error'); }
  };

  const createEmployee = async (e) => {
    e.preventDefault();
    try {
      await operationsApi.saveEmployee(employeeForm);
      flash(`Employee ${employeeForm.employee_id} saved.`);
      setEmployeeForm((x) => ({ ...x, employee_id: '', employee_name: '', email: '' }));
      await loadSiteData(site);
    } catch (e2) { flash(e2.message || 'Employee record could not be saved.', 'error'); }
  };

  const reconcilePosition = async (e) => {
    e.preventDefault();
    const payload = { ...reconcileForm, site_code: reconcileForm.site_code || site };
    if (!payload.site_code) {
      flash('Select a site before saving the reconciliation.', 'error');
      return;
    }
    try {
      await operationsApi.reconcileOpeningPosition(payload);
      flash(`Opening position recorded for ${payload.device_serial}.`);
      setReconcileForm((x) => ({ ...x, site_code: payload.site_code, device_serial: '', reason: '' }));
      await loadSiteData(payload.site_code);
      await loadReconciliationHistory();
    } catch (e2) { flash(e2.message || 'Reconciliation failed.', 'error'); }
  };

  const loadReconciliationHistory = async () => {
    if (!site || !(can('inventory', 'view') || can('inventory', 'reconcile') || can('admin_audit', 'view'))) return;
    setReconciliationHistoryLoading(true);
    try {
      const rows = await operationsApi.listInventoryReconciliationHistory(site, reconciliationHistorySearch);
      setReconciliationHistory(Array.isArray(rows) ? rows : []);
    } catch (e) { flash(e.message || 'Reconciliation history could not be loaded.', 'error'); }
    finally { setReconciliationHistoryLoading(false); }
  };

  const updateOperationsCondition = async (e) => {
    e.preventDefault();
    try {
      if (conditionForm.physical_condition === 'damaged' && !conditionForm.physical_condition_detail) return flash('Select a detailed damage condition.', 'error');
      if (conditionForm.functional_condition === 'not_working' && !conditionForm.functional_condition_detail) return flash('Select a detailed functional condition.', 'error');
      await operationsApi.updateOperationsCondition({ ...conditionForm, site_code: conditionForm.site_code || site });
      flash(`Condition updated for ${conditionForm.device_serial}. Stock state was recalculated without changing holder or site.`);
      setConditionForm((x) => ({ ...x, device_serial: '', physical_condition_detail: '', functional_condition_detail: '', reason: '' }));
      await loadSiteData(site);
    } catch (e2) { flash(e2.message || 'Operations condition update failed.', 'error'); }
  };


  const addStoScan = (e) => {
    e.preventDefault();
    const scan = stoForm.scan_value.trim();
    if (!scan) return;
    if (stoScans.some((value) => value.toLowerCase() === scan.toLowerCase())) return flash('This device is already in the STO scan list.', 'error');
    setStoScans((rows) => [...rows, scan]);
    setStoForm((x) => ({ ...x, scan_value: '' }));
  };

  const createStoRequest = async () => {
    if (!stoForm.to_site_code) return flash('Select a destination site.', 'error');
    if (!stoForm.to_department) return flash('Select the receiving department.', 'error');
    if (!stoScans.length) return flash('Scan at least one HHD before creating the STO request.', 'error');
    try {
      const result = await operationsApi.createStoRequest(site, stoForm.to_site_code, stoForm.to_department, stoScans, stoForm.notes);
      flash(result.status === 'pending_approval'
        ? `${result.sto_number} created. Site approval is pending; no device has been dispatched.`
        : `${result.sto_number} request created and approved for dispatch.`);
      setStoScans([]);
      setStoForm({ to_site_code: site, to_department: 'it', scan_value: '', notes: '' });
      await loadSiteData(site);
    } catch (e2) { flash(e2.message || 'STO request could not be created.', 'error'); }
  };

  const approveStoRequest = async (row) => {
    const notes = window.prompt(`Approval remarks for ${row.sto_number} (optional):`, '') || '';
    try {
      await operationsApi.approveSto(row.id, notes);
      flash(`${row.sto_number} approved. Asset Manager can now dispatch it.`);
      await loadSiteData(site);
    } catch (e2) { flash(e2.message || 'STO approval failed.', 'error'); }
  };

  const rejectStoRequest = async (row) => {
    const reason = window.prompt(`Reason for rejecting ${row.sto_number}:`, '');
    if (!reason || !reason.trim()) return;
    try {
      await operationsApi.rejectSto(row.id, reason.trim());
      flash(`${row.sto_number} rejected. Stock remains in Operations.`);
      await loadSiteData(site);
    } catch (e2) { flash(e2.message || 'STO rejection failed.', 'error'); }
  };

  const dispatchStoRequest = async (row) => {
    const notes = window.prompt(`Dispatch remarks for ${row.sto_number} (optional):`, '') || '';
    try {
      await operationsApi.dispatchSto(row.id, notes);
      flash(`${row.sto_number} physically dispatched to ${human(row.to_department)}.`);
      await loadSiteData(site);
    } catch (e2) { flash(e2.message || 'STO dispatch failed.', 'error'); }
  };

  const selectedIncomingSto = stoRows.find((r) => r.id === stoReceiveForm.sto_id);
  const receiveStoDevice = async (e) => {
    e.preventDefault();
    if (!selectedIncomingSto || !stoReceiveForm.scan_value.trim()) return flash('Select an incoming dispatched STO and scan its HHD.', 'error');
    try {
      const result = await operationsApi.receiveStoDevice(
        stoReceiveForm.sto_id, stoReceiveForm.scan_value.trim(),
        selectedIncomingSto.to_department, stoReceiveForm.notes,
      );
      flash(`${result.device_serial} received into ${human(result.to_department)} against ${result.sto_number}. ${result.remaining_devices} device(s) pending.`);
      setStoReceiveForm((x) => ({ ...x, scan_value: '', notes: '' }));
      await loadSiteData(site);
    } catch (e2) { flash(e2.message || 'STO receipt failed.', 'error'); }
  };
  const nav = useMemo(() => {    const items = [{ id: 'overview', label: 'Overview', icon: LayoutDashboard }, { id: 'account', label: 'Account & Password', icon: LockKeyhole }];
    if (can('inventory', 'view')) items.push({ id: 'inventory', label: 'Inventory', icon: Boxes });    if (can('employee_collection', 'view') || can('employee_collection', 'scan_assign') || can('hoto', 'acknowledge') || can('hoto', 'create') || can('inventory', 'repair')) items.push({ id: 'custody', label: 'Shift Custody & Verification', icon: ScanLine });
    if (can('inventory', 'condition_history')) items.push({ id: 'condition-dashboard', label: 'Condition dashboard', icon: Activity });    if (can('shift_management', 'manage')) items.push({ id: 'shift-admin', label: 'Site Shift Management', icon: Clock3 });
    if (can('hoto', 'view') || can('hoto', 'create')) items.push({ id: 'hoto', label: 'Shift HOTO', icon: ArrowLeftRight });
    if (can('hoto', 'view')) items.push({ id: 'hoto-report', label: 'Shift-wise HHD Deployment', icon: FileClock });
    if (can('hoto', 'view')) items.push({ id: 'process-wise-hhd-report', label: 'Process-wise HHD Deployment', icon: Activity });
    if (can('admin_employees', 'view')) items.push({ id: 'employees', label: 'On-roll employees', icon: Users });
    if (can('admin_users', 'view') || can('admin_users', 'create')) items.push({ id: 'users', label: 'Users & IDs', icon: UserRoundPlus });
    if (can('admin_roles', 'view')) items.push({ id: 'roles', label: 'Roles & permissions', icon: ShieldCheck });
    if (can('offroll_workers', 'view') || can('offroll_workers', 'sync')) items.push({ id: 'hr', label: 'HR TL/GC master', icon: FileClock });
    if (can('inventory', 'reconcile')) items.push({ id: 'reconcile', label: 'Opening stock reconciliation', icon: Wrench });
    if (can('inventory', 'view') || can('inventory', 'add') || can('inventory', 'manage_products') || can('sto', 'view') || can('sto', 'create') || can('sto', 'dispatch') || can('sto', 'receive') || can('sto', 'request')) items.push({ id: 'sto', label: 'Inventory & STO', icon: Package });
    if (can('inventory', 'view') || can('admin_audit', 'view')) items.push({ id: 'movement', label: 'IMEI movement ledger', icon: Activity });
    return items;
  }, [can]);

  useEffect(() => { if (!nav.some((n) => n.id === page)) setPage('overview'); }, [nav, page]);

  const maxWeeklyChanges = Math.max(1, ...((conditionDashboard?.weekly || []).map((w) => Number(w.total_changes) || 0)));
  const holderBySerial = new Map(holderRows.map((row) => [String(row.device_serial || '').toUpperCase(), row]));
  const isHotoTakeover = (row) => { const type = String(row.transaction_type || '').toLowerCase(); return type.includes('takeover') || type.includes('return'); };
  // The captured scan is the only effective identity used by Shift-wise reporting.
  const handoverValinorByAssignment = new Map(hotoReportRows
    .filter((row) => !isHotoTakeover(row) && row.primary_assignment_id && row.scanned_id)
    .map((row) => [String(row.primary_assignment_id), String(row.scanned_id).trim()]));
  const workerByValinor = new Map((offrollWorkers || [])
    .filter((worker) => worker.valinor_id)
    .map((worker) => [String(worker.valinor_id).trim().toUpperCase(), worker]));
  const gcValinorIdForRow = (row) => {
    const transactionScannedId = isHotoTakeover(row)
      ? (handoverValinorByAssignment.get(String(row.primary_assignment_id || '')) || row.scanned_id)
      : row.scanned_id;
    return String(transactionScannedId || '').trim();
  };
  const gcOfficialValinorIdForRow = (row) => String(row.effective_valinor_id || row.to_holder_valinor_id || '').trim();
  const gcEmployeeIdForRow = (row) => {
    if (row.resolved_gc_employee_id) return String(row.resolved_gc_employee_id).trim();
    const rawEmployeeId = String((isHotoTakeover(row) ? row.from_holder_employee_id : row.to_holder_employee_id) || '').trim();
    const valinor = String(row.effective_valinor_id || row.to_holder_valinor_id || '').trim().toUpperCase();
    const matchedWorker = valinor ? workerByValinor.get(valinor) : null;
    if (matchedWorker && matchedWorker.employee_id) return matchedWorker.employee_id;
    if (rawEmployeeId && /^SFXPROD/i.test(rawEmployeeId)) {
      const worker = workerByValinor.get(rawEmployeeId.toUpperCase());
      return worker && worker.employee_id ? worker.employee_id : '—';
    }
    return rawEmployeeId || '—';
  };
  const baseFilteredHotoReportRows = hotoReportRows.filter((row) => {
    const date = String(row.shift_date || row.shift_business_date || '');
    if (hotoReportDateRange.fromDate && date < hotoReportDateRange.fromDate) return false;
    if (hotoReportDateRange.toDate && date > hotoReportDateRange.toDate) return false;
    if (hotoReportShift !== 'all' && String(row.shift_code || '').toUpperCase() !== hotoReportShift) return false;
    const q = [row.device_serial, row.to_holder_name, row.from_holder_name, row.to_holder_employee_id, row.from_holder_employee_id, gcValinorIdForRow(row), row.transaction_type, row.shift_code].join(' ').toLowerCase();
    return q.includes(hotoReportSearch.toLowerCase());
  });
  const closedAssignmentKeys = new Set(baseFilteredHotoReportRows.filter(isHotoTakeover).map((row) => String(row.primary_assignment_id || '')));
  const filteredHotoReportRows = baseFilteredHotoReportRows.filter((row) => {
    if (hotoReportEventFilter === 'all') return true;
    if (hotoReportEventFilter === 'handover') return !isHotoTakeover(row);
    if (hotoReportEventFilter === 'takeover') return isHotoTakeover(row);
    return !isHotoTakeover(row) && !closedAssignmentKeys.has(String(row.primary_assignment_id || ''));
  });
  const handedOverHhdSerials = new Set(filteredHotoReportRows
    .filter((row) => !isHotoTakeover(row))
    .map((row) => String(row.device_serial || '').trim().toUpperCase()).filter(Boolean));
  const takenOverHhdSerials = new Set(filteredHotoReportRows
    .filter(isHotoTakeover)
    .map((row) => String(row.device_serial || '').trim().toUpperCase()).filter(Boolean));
  const pendingHhdSerials = new Set([...handedOverHhdSerials].filter((serial) => !takenOverHhdSerials.has(serial)));
  const handedOverHhdCount = handedOverHhdSerials.size;
  const takenOverHhdCount = takenOverHhdSerials.size;
  const pendingHhdCount = pendingHhdSerials.size;
  const totalOperationsHhds = can('inventory', 'view')
    ? new Set(holderRows.filter((row) => String(row.owner_department || '').toLowerCase() === 'operations').map((row) => String(row.device_serial || '').trim().toUpperCase()).filter(Boolean)).size
    : null;
  const uniqueGcTlHolders = new Set(filteredHotoReportRows.map((row) => {
    const takeover = isHotoTakeover(row);
    return String((takeover ? row.from_holder_employee_id : row.to_holder_employee_id) || (takeover ? row.from_holder_name : row.to_holder_name) || '').trim().toLowerCase();
  }).filter(Boolean)).size;
  const shiftWiseSummary = filteredHotoReportRows.reduce((acc, row) => {
    const key = [row.shift_date || row.shift_business_date || 'unknown', row.shift_code || 'unknown'].join('|');
    if (!acc[key]) acc[key] = { date: row.shift_date || row.shift_business_date || '—', shift: row.shift_code || '—', handovers: 0, takeovers: 0, devices: new Set() };
    if (isHotoTakeover(row)) acc[key].takeovers += 1; else acc[key].handovers += 1;
    if (row.device_serial) acc[key].devices.add(String(row.device_serial).trim().toUpperCase());
    return acc;
  }, {});
  const shiftWiseSummaryRows = Object.values(shiftWiseSummary).sort((a,b) => b.date.localeCompare(a.date) || a.shift.localeCompare(b.shift));
  const hotoDeploymentSummary = filteredHotoReportRows.reduce((acc, row) => {
    const type = String(row.transaction_type || '').toLowerCase();
    const isTakeover = type.includes('takeover') || type.includes('return');
    const gcName = isTakeover ? row.from_holder_name : row.to_holder_name;
    const gcId = gcEmployeeIdForRow(row);
    const gcValinorId = gcValinorIdForRow(row);
    const officialValinorId = gcOfficialValinorIdForRow(row);
    const key = [row.shift_date || row.shift_business_date || 'unknown', row.shift_code || 'unknown', gcId || gcName || 'unknown'].join('|');
    if (!acc[key]) acc[key] = { date: row.shift_date || row.shift_business_date || '—', shift: row.shift_code || '—', gcName: gcName || 'Not recorded', gcId: gcId || '—', gcValinorId: gcValinorId || '—', officialValinorId: officialValinorId || '—', subCostCenter: row.sub_cost_center || null, process: row.process || null, handovers: 0, takeovers: 0, devices: new Set() };
    else {
      if ((!acc[key].gcValinorId || acc[key].gcValinorId === '—') && gcValinorId) acc[key].gcValinorId = gcValinorId;
      if ((!acc[key].officialValinorId || acc[key].officialValinorId === '—') && officialValinorId) acc[key].officialValinorId = officialValinorId;
    }
    if (!acc[key].subCostCenter && row.sub_cost_center) acc[key].subCostCenter = row.sub_cost_center;
    if (!acc[key].process && row.process) acc[key].process = row.process;
    if (isTakeover) acc[key].takeovers += 1; else acc[key].handovers += 1;
    if (row.device_serial) acc[key].devices.add(row.device_serial);
    return acc;
  }, {});
  const hotoSummaryRows = Object.values(hotoDeploymentSummary).sort((a,b) => b.date.localeCompare(a.date) || a.shift.localeCompare(b.shift) || a.gcName.localeCompare(b.gcName));
  const hotoPageSize = 10;
  const hotoHistoryPageCount = Math.max(1, Math.ceil(filteredHotoReportRows.length / hotoPageSize));
  const hotoSummaryPageCount = Math.max(1, Math.ceil(hotoSummaryRows.length / hotoPageSize));
  const pagedHotoHistoryRows = filteredHotoReportRows.slice((hotoHistoryPage - 1) * hotoPageSize, hotoHistoryPage * hotoPageSize);
  const pagedHotoSummaryRows = hotoSummaryRows.slice((hotoSummaryPage - 1) * hotoPageSize, hotoSummaryPage * hotoPageSize);
  const pageRange = (pageNumber, total, pageCount) => total ? `Showing ${(pageNumber - 1) * hotoPageSize + 1}–${Math.min(pageNumber * hotoPageSize, total)} of ${total} records · Page ${pageNumber} of ${pageCount}` : 'Showing 0 records · Page 1 of 1';
  const exportHotoDeploymentReport = async () => {
    // Reuse the same process-wise report mapping that already supplies Valinor IDs in its export.
    const exportScannedId = (row) => gcValinorIdForRow(row) || '';
    const columns = [
      ['Shift Date', (r) => r.shift_date || r.shift_business_date], ['Shift', (r) => r.shift_code],
      ['Transaction Type', (r) => r.transaction_type], ['HHD Serial', (r) => r.device_serial],
      ['IMEI', (r) => holderBySerial.get(String(r.device_serial || '').toUpperCase())?.imei_number],
      ['GC / TL Name', (r) => String(r.transaction_type || '').toLowerCase().includes('takeover') ? r.from_holder_name : r.to_holder_name],
      ['GC / TL Employee ID', (r) => isHotoTakeover(r) ? r.from_holder_employee_id : r.to_holder_employee_id],
      ['GC / TL Valinor ID', (r) => gcOfficialValinorIdForRow(r)],
      ['GC / TL Scanned ID', (r) => exportScannedId(r)],
      ['Sub Cost Center', (r) => r.sub_cost_center], ['Process', (r) => r.process],
      ['From Holder', (r) => r.from_holder_name || r.from_holder_employee_id || r.from_holder_type],
      ['To Holder', (r) => r.to_holder_name || r.to_holder_employee_id || r.to_holder_type],
      ['Performed At', (r) => r.performed_at], ['Validation Source', (r) => r.worker_validation_source],
      ['Manual Override Reason', (r) => r.manual_override_reason], ['Notes', (r) => r.notes],
    ];
    const cell = (v) => '"' + String(v ?? '').replace(/"/g, '""') + '"';
    const lines = [columns.map(([label]) => cell(label)).join(',')];
    filteredHotoReportRows.forEach((row) => lines.push(columns.map(([, getter]) => cell(getter(row))).join(',')));
    const blob = new Blob(['\uFEFF' + lines.join('\r\n')], { type: 'text/csv;charset=utf-8;' });
    const url = URL.createObjectURL(blob);
    const link = document.createElement('a');
    link.href = url;
    link.download = 'HHD_Shift_Wise_Deployment_' + site.replace(/[^a-z0-9_-]/gi, '_') + '_' + new Date().toISOString().slice(0, 10) + '.csv';
    document.body.appendChild(link); link.click(); link.remove(); URL.revokeObjectURL(url);
  };
  useEffect(() => { setHotoHistoryPage(1); setHotoSummaryPage(1); }, [hotoReportDateRange, hotoReportShift, hotoReportSearch, hotoReportEventFilter]);


  const kolkataDate = (date) => new Intl.DateTimeFormat('en-CA', { timeZone: 'Asia/Kolkata', year: 'numeric', month: '2-digit', day: '2-digit' }).format(date);
  const defaulterToday = kolkataDate(new Date());
  const defaulterStart = (() => {
    if (defaulterPeriod === 'daily') return defaulterToday;
    if (defaulterPeriod === 'monthly') return defaulterToday.slice(0,7) + '-01';
    const d = new Date(Date.now() - 6 * 86400000);
    return kolkataDate(d);
  })();
  const defaulterEvents = (() => {
    const rows = [...hotoReportRows].sort((a,b) => new Date(a.performed_at) - new Date(b.performed_at));
    const handoversByAssignment = new Map();
    rows.filter((row) => !isHotoTakeover(row)).forEach((row) => {
      if (row.primary_assignment_id) handoversByAssignment.set(String(row.primary_assignment_id), row);
    });
    const flagged = [];
    rows.filter(isHotoTakeover).forEach((takeover) => {
      const handover = handoversByAssignment.get(String(takeover.primary_assignment_id || ''));
      if (!handover) return;
      const handoverCondition = String(handover.physical_condition || '').toLowerCase().trim();
      const takeoverCondition = String(takeover.physical_condition || '').toLowerCase().trim();
      const handoverDetail = String(handover.physical_condition_detail || '').trim();
      const takeoverDetail = String(takeover.physical_condition_detail || '').trim();
      const goodToDamaged = handoverCondition === 'good' && takeoverCondition === 'damaged';
      const changedDamageDetail = handoverCondition === 'damaged' && takeoverCondition === 'damaged'
        && handoverDetail && takeoverDetail && handoverDetail.toLowerCase() !== takeoverDetail.toLowerCase();
      if (!goodToDamaged && !changedDamageDetail) return;
      const handoverDate = String(handover.shift_date || handover.shift_business_date || kolkataDate(new Date(handover.performed_at))).slice(0,10);
      if (handoverDate < defaulterStart || handoverDate > defaulterToday) return;
      flagged.push({
        device: handover.device_serial, gcName: handover.to_holder_name || takeover.from_holder_name || 'Not recorded',
        employeeId: handover.to_holder_employee_id || takeover.from_holder_employee_id || '',
        process: handover.process || takeover.process || 'Unmapped',
        handoverDate, handoverShift: handover.shift_code || '—',
        takeoverDate: String(takeover.shift_date || takeover.shift_business_date || kolkataDate(new Date(takeover.performed_at))).slice(0,10),
        takeoverShift: takeover.shift_code || '—', handoverCondition, handoverDetail: handoverDetail || '—',
        takeoverDetail: takeoverDetail || '—', reason: goodToDamaged ? 'Good → Damaged' : 'Damage detail changed',
      });
    });
    return flagged.sort((a,b) => b.handoverDate.localeCompare(a.handoverDate));
  })();
  const defaulterSummary = Object.values(defaulterEvents.reduce((acc, event) => {
    const key = event.employeeId || event.gcName;
    if (!acc[key]) acc[key] = { ...event, devices: new Set(), events: 0, shifts: new Set(), dates: new Set() };
    acc[key].devices.add(event.device); acc[key].events += 1;
    acc[key].shifts.add(event.handoverShift); acc[key].dates.add(event.handoverDate);
    return acc;
  }, {})).sort((a,b) => b.devices.size - a.devices.size || b.events - a.events || a.gcName.localeCompare(b.gcName)).slice(0,10);

  const filteredHolderRows = holderRows.filter((d) => {
    const query = `${d.device_serial} ${d.imei_number || ''} ${d.current_gc_tl_name || ''} ${d.current_gc_tl_employee_id || ''} ${d.current_holder_employee_id || ''}`.toLowerCase();
    if (!query.includes(search.toLowerCase())) return false;
    const holder = d.current_gc_tl_name ? 'gc_tl' : String(d.current_holder_type || '').toLowerCase().includes('asset') || ['site_it', 'it'].includes(String(d.owner_department || '').toLowerCase()) ? 'asset_manager' : String(d.owner_department || '').toLowerCase() === 'operations' ? 'operations' : 'other';
    if (holderTypeFilter !== 'all' && holder !== holderTypeFilter) return false;
    const hotoDate = d.last_hoto_at
      ? new Intl.DateTimeFormat('en-CA', { timeZone: 'Asia/Kolkata', year: 'numeric', month: '2-digit', day: '2-digit' }).format(new Date(d.last_hoto_at))
      : '';
    if (holderDateRange.fromDate && (!hotoDate || hotoDate < holderDateRange.fromDate)) return false;
    if (holderDateRange.toDate && (!hotoDate || hotoDate > holderDateRange.toDate)) return false;
    return true;
  });
  const exportHolderRegister = () => {
    const columns = [
      ['Asset Serial', 'device_serial'], ['IMEI', 'imei_number'], ['Site', 'site_code'],
      ['Stock State', 'stock_state'], ['Owner Department', 'owner_department'],
      ['Current Holder', null], ['GC / TL Name', 'current_gc_tl_name'],
      ['GC / TL Employee ID', 'current_gc_tl_employee_id'], ['Last HOTO', 'last_hoto_at'],
      ['Physical Condition', 'physical_condition'], ['Functional Condition', 'functional_condition'],
    ];
    const csvCell = (value) => `"${String(value ?? '').replace(/"/g, '""')}"`;
    const rows = [columns.map(([label]) => csvCell(label)).join(',')];
    filteredHolderRows.forEach((d) => rows.push(columns.map(([, key], index) => csvCell(
      index === 5 ? (d.current_gc_tl_name ? 'With GC / TL' : human(d.current_holder_type || d.owner_department || d.stock_state)) : d[key]
    )).join(',')));
    const blob = new Blob([`\\uFEFF${rows.join('\\r\\n')}`], { type: 'text/csv;charset=utf-8;' });
    const url = URL.createObjectURL(blob);
    const link = document.createElement('a');
    link.href = url;
    link.download = `HHD_Holder_Register_${(holderRegisterSite || site || 'site').replace(/[^a-z0-9_-]/gi, '_')}_${new Date().toISOString().slice(0, 10)}.csv`;
    document.body.appendChild(link); link.click(); link.remove(); URL.revokeObjectURL(url);
  };
  const exportMovementLedger = async () => {
    try {
      setBusy(true);
      if (!movementFromDate || !movementToDate || movementFromDate > movementToDate) {
        throw new Error('Select a valid movement ledger date range.');
      }
      const rows = await operationsApi.exportDeviceMovements(site, {
        fromDate: movementFromDate,
        toDate: movementToDate,
        eventFilter: movementEventFilter,
        search: movementAppliedSearch,
      });
      const visibleRows = Array.isArray(rows) ? rows : [];
      const columns = [
        ['Record Type','record_type'],['Ledger ID','ledger_id'],['Date / Time','performed_at'],['Site','site_code'],
        ['HHD Serial','device_serial'],['IMEI','imei_number'],['Movement / Record Type','event_type'],
        ['From Department','from_department'],['To Department','to_department'],['From Holder Type','from_holder_type'],
        ['From Holder ID','from_holder_id'],['To Holder Type','to_holder_type'],['To Holder ID','to_holder_id'],
        ['Current Owner Department','current_owner_department'],['Current Stock Status','current_stock_status'],
        ['Verification Status','verification_status'],['Current Holder Type','current_holder_type'],
        ['Current Holder Employee ID','current_holder_employee_id'],['Event Physical Condition','physical_condition'],
        ['Event Functional Condition','functional_condition'],['Current Physical Condition','current_physical_condition'],
        ['Current Functional Condition','current_functional_condition'],['Assignment Status','assignment_status'],
        ['STO Status','sto_status'],['Reference Type','reference_type'],['Reference ID','reference_id'],
        ['Remarks','notes'],['Performed By','performed_by_name'],['Performed By User ID','performed_by'],
        ['Current Position Updated At','current_position_updated_at'],['Metadata','metadata']
      ];
      const cell = (value) => {
        const raw = value == null ? '' : typeof value === 'object' ? JSON.stringify(value) : String(value);
        return `"${raw.replace(/"/g, '""')}"`;
      };
      const csvRows = [columns.map(([label]) => cell(label)).join(',')];
      visibleRows.forEach((row) => csvRows.push(columns.map(([, key]) => cell(row[key])).join(',')));
      const blob = new Blob([`\\uFEFF${csvRows.join('\\r\\n')}`], { type: 'text/csv;charset=utf-8;' });
      const url = URL.createObjectURL(blob);
      const link = document.createElement('a');
      link.href = url;
      link.download = `HHD_IMEI_Movement_Ledger_${String(site || 'site').replace(/[^a-z0-9_-]/gi, '_')}_${movementFromDate}_to_${movementToDate}.csv`;
      document.body.appendChild(link); link.click(); link.remove(); URL.revokeObjectURL(url);
      flash(`Exported ${visibleRows.length} records matching the selected ledger filters.`, 'success');
    } catch (err) {
      flash(err.message || 'Unable to export movement ledger.', 'error');
    } finally {
      setBusy(false);
    }
  };
  const summary = workspace?.summary || {};
  const primaryRoleName = roleName(primaryRole || roleAssignments[0]?.role_code);

  if (initializing) return <div className="ol-auth-shell"><div className="ol-auth-card">Checking secure session…</div></div>;

  if (inviteMode) return (
    <div className="ol-auth-shell"><form className="ol-auth-card" onSubmit={completeInvite}>
      <div className="ol-brand"><div className="ol-brand-mark"><Boxes size={21}/></div><div><strong>HHD<span>•</span>Control</strong><small>ACCOUNT ACTIVATION</small></div></div>
      <h1>Set or reset your password</h1><p className="ol-muted">Your secure account link has been verified. Set a new password to continue.</p>
      <Field label="New password"><input type="password" value={invitePassword} onChange={(e) => setInvitePassword(e.target.value)} minLength={6} maxLength={72} autoComplete="new-password" required/></Field>
      <Field label="Confirm password"><input type="password" value={invitePasswordConfirm} onChange={(e) => setInvitePasswordConfirm(e.target.value)} minLength={6} maxLength={72} autoComplete="new-password" required/></Field>
      {error && <div className="ol-alert ol-alert-error">{error}</div>}
      <Button type="submit" disabled={busy || !invitePassword || !invitePasswordConfirm}>{busy ? 'Saving…' : 'Set password and continue'}</Button>
    </form></div>
  );

  if (!session || !context) return (
    <div className="ol-auth-shell"><form className="ol-auth-card" onSubmit={login}>
      <div className="ol-brand"><div className="ol-brand-mark"><Boxes size={21}/></div><div><strong>HHD<span>•</span>Control</strong><small>ASSET OPERATIONS PLATFORM</small></div></div>
      <h1>Sign in to Operations</h1><p className="ol-muted">Use the application account created by your administrator.</p>
      <Field label="Work email"><input type="email" autoComplete="username" value={loginForm.email} onChange={(e) => setLoginForm({ ...loginForm, email: e.target.value })} required/></Field>
      <Field label="Password"><input type="password" autoComplete="current-password" value={loginForm.password} onChange={(e) => setLoginForm({ ...loginForm, password: e.target.value })} required/></Field>
      {error && <div className="ol-alert ol-alert-error">{error}</div>}
      {notice && <div className="ol-alert ol-alert-info">{notice}</div>}
      <Button type="submit" disabled={busy || !loginForm.email || !loginForm.password}>{busy ? 'Signing in…' : 'Sign in securely'}</Button>
      <button type="button" className="ol-text-button" onClick={forgotPassword} disabled={busy || !loginForm.email}>Forgot password?</button>
      {forgotPasswordSent && <div className="ol-alert ol-alert-info">Check your registered inbox for the password recovery link.</div>}
      <small className="ol-auth-foot">Supabase Auth · Role and site permissions are checked by the server.</small>
    </form></div>
  );

  return <div className="ol-app-shell">
    <aside className="ol-sidebar">
      <div className="ol-brand"><div className="ol-brand-mark"><Boxes size={20}/></div><div><strong>HHD<span>•</span>Control</strong><small>ASSET OPERATIONS</small></div></div>
      <div className="ol-sidebar-site"><span>ACTIVE SITE</span><select value={site} onChange={(e) => setSite(e.target.value)}>{siteOptions.map((s) => <option key={s} value={s}>{s}</option>)}</select></div>
      <nav className="ol-nav">{nav.map((item) => { const Icon = item.icon; return <button key={item.id} className={page === item.id ? 'active' : ''} onClick={() => setPage(item.id)}><Icon size={17}/><span>{item.label}</span><ChevronRight size={15}/></button>; })}</nav>
      <div className="ol-sidebar-user"><div className="ol-avatar">{(profile?.full_name || 'U').split(' ').map((x) => x[0]).join('').slice(0, 2).toUpperCase()}</div><div><strong>{profile?.full_name}</strong><small>{primaryRoleName} · {profile?.employee_id || 'Admin account'}</small></div></div>
      <button className="ol-logout" onClick={logout}><LogOut size={16}/> Sign out</button>
    </aside>

    <main className="ol-main">
      <header className="ol-topbar"><div><span className="ol-eyebrow">OPERATIONS CONTROL CENTRE</span><h1>{nav.find((n) => n.id === page)?.label || 'Overview'}</h1></div><div className="ol-top-actions"><Pill tone="success">Live backend</Pill><span className="ol-top-user">{profile?.full_name}</span><button className="ol-icon-btn" onClick={refresh} disabled={busy} title="Refresh"><RefreshCw size={17} className={busy ? 'ol-spin' : ''}/></button></div></header>
      {(error || notice) && <div className={`ol-banner ${error ? 'ol-banner-error' : 'ol-banner-success'}`}><span>{error || notice}</span><button onClick={() => { setError(''); setNotice(''); }}><X size={15}/></button></div>}
      {busy && <div className="ol-loading"><span/></div>}

 
      {page === 'account' && <Panel title="My account & password" subtitle="All application roles can update their own password. Passwords are never visible to administrators or stored in the business database.">
        <div className="ol-account-summary">
          <div><span>ACCOUNT HOLDER</span><strong>{profile?.full_name}</strong><small>{profile?.employee_id || 'Admin account'} · {primaryRoleName}</small></div>
          <div><span>REGISTERED EMAIL</span><strong>{profile?.email || '—'}</strong><small>Used for password recovery</small></div>
          <div><span>ACTIVE SITE</span><strong>{site || '—'}</strong><small>{roleAssignments.map((r) => r.site_code === '*' ? 'All sites' : r.site_code).filter((x, i, arr) => arr.indexOf(x) === i).join(', ')}</small></div>
        </div>
        <form className="ol-form-grid ol-password-form" onSubmit={savePasswordChange}>
          <Field label="Current password"><input type="password" autoComplete="current-password" value={passwordForm.current} onChange={(e) => setPasswordForm({ ...passwordForm, current: e.target.value })} required/></Field>
          <Field label="New password (minimum 6 characters)"><input type="password" autoComplete="new-password" minLength={6} maxLength={72} value={passwordForm.next} onChange={(e) => setPasswordForm({ ...passwordForm, next: e.target.value })} required/></Field>
          <Field label="Confirm new password"><input type="password" autoComplete="new-password" minLength={6} maxLength={72} value={passwordForm.confirm} onChange={(e) => setPasswordForm({ ...passwordForm, confirm: e.target.value })} required/></Field>
          <div className="ol-form-actions"><Button type="submit" disabled={busy}>Change my password</Button></div>
        </form>
        <div className="ol-form-note">Forgot your password? Sign out and use “Forgot password?” on the login screen. A recovery link is sent only to your registered email.</div>
      </Panel>}

      {page === 'overview' && <>
        <div className="ol-welcome"><div><span className="ol-eyebrow">SITE WORKSPACE</span><h2>{site || 'No site assigned'}</h2><p>Authenticated as {primaryRoleName}. Only assigned site and record permissions are available.</p></div><Pill tone="info">{currentRoles.map((r) => roleLabel(r)).join(' / ') || 'No role'}</Pill></div>

        <Panel title="GC / TL Defaulter Dashboard" subtitle="Good-at-handover to Damaged-at-takeover, or Damaged-to-Damaged with a changed recorded damage detail. Period is based on handover date.">
          <div className="ol-holder-filters">
            <Field label="Period"><select value={defaulterPeriod} onChange={(e) => setDefaulterPeriod(e.target.value)}><option value="daily">Daily · Today</option><option value="weekly">Weekly · Last 7 days</option><option value="monthly">Monthly · Current month</option></select></Field>
            <Pill tone="info">{defaulterEvents.length} flagged HHD events</Pill>
            <Button tone="secondary" onClick={loadHotoDeploymentReport} disabled={hotoReportLoading}><RefreshCw size={15}/> Refresh data</Button>
          </div>
          <Panel title="Top 10 GC / TL defaulters" subtitle="Ranked by distinct affected HHDs.">
            <div className="ol-simple-table"><table><thead><tr><th>Rank</th><th>GC / TL</th><th>Employee ID</th><th>Process</th><th>Unique HHDs</th><th>Events</th><th>Handover dates</th><th>Shifts</th></tr></thead><tbody>{defaulterSummary.map((g,i) => <tr key={g.employeeId || g.gcName}><td>{i+1}</td><td>{g.gcName}</td><td className="ol-mono">{g.employeeId || '—'}</td><td>{g.process}</td><td><strong>{g.devices.size}</strong></td><td>{g.events}</td><td>{[...g.dates].sort().join(', ')}</td><td>{[...g.shifts].sort().join(', ')}</td></tr>)}{!defaulterSummary.length && <tr><td colSpan="8"><Empty title={hotoReportLoading ? 'Loading defaulter data' : 'No defaulter events found'} detail="No matching condition discrepancies were found for this period."/></td></tr>}</tbody></table></div>
          </Panel>
          <Panel title="Defaulter HHD event details" subtitle="Matched HOTO assignment-level condition discrepancies.">
            <div className="ol-simple-table"><table><thead><tr><th>HHD Serial</th><th>GC / TL</th><th>Employee ID</th><th>Process</th><th>Handover date / shift</th><th>Takeover date / shift</th><th>Handover condition</th><th>Takeover condition</th><th>Flag</th></tr></thead><tbody>{defaulterEvents.map((e,i) => <tr key={e.device + '-' + e.employeeId + '-' + e.handoverDate + '-' + i}><td className="ol-mono">{e.device}</td><td>{e.gcName}</td><td className="ol-mono">{e.employeeId || '—'}</td><td>{e.process}</td><td>{e.handoverDate} / {e.handoverShift}</td><td>{e.takeoverDate} / {e.takeoverShift}</td><td>{human(e.handoverCondition)} · {e.handoverDetail}</td><td>{human(e.takeoverCondition)} · {e.takeoverDetail}</td><td><Pill tone="warning">{e.reason}</Pill></td></tr>)}{!defaulterEvents.length && <tr><td colSpan="9"><Empty title="No discrepancy events" detail="No qualifying HOTO condition changes in this period."/></td></tr>}</tbody></table></div>
          </Panel>
        </Panel>

        <div className="ol-metric-grid">
          <Metric title="Available Ops stock" value={fmt(summary.available)} note="Good + working; subject to STO / Asset Manager custody validation" icon={Boxes} tone="blue"/>
          <Metric title="GC / TL deployed HHDs" value={fmt(summary.assigned)} note="Physical devices currently held on shift" icon={Smartphone} tone="violet"/>
          <Metric title="Damaged / quarantine / maintenance" value={fmt(summary.quarantined)} note="Damaged unassigned, quarantined or under maintenance" icon={Wrench} tone="amber"/>
          <Metric title="Lost devices" value={fmt(summary.lost)} note="Removed from available stock" icon={AlertTriangle} tone="red"/>
        </div>
        <Panel title="Current HHD holder register" subtitle="Live device-level custody. GC/TL names are visible to users with site inventory-view permission, without exposing HOTO history." action={<div className="ol-actions-inline"><Pill tone="info">{filteredHolderRows.length} devices</Pill><Button tone="secondary" onClick={exportHolderRegister} disabled={!filteredHolderRows.length}><Download size={15}/> Export CSV</Button></div>}>
          <div className="ol-holder-filters">
            <label className="ol-holder-search"><span>Search</span><div className="ol-toolbar"><Search size={16}/><input value={search} onChange={(e) => setSearch(e.target.value)} placeholder="Search IMEI, serial, GC name or employee ID"/></div></label>
            <Field label="Site"><select value={holderRegisterSite || site} onChange={async (e) => { const nextSite = e.target.value; setHolderRegisterSite(nextSite); try { setBusy(true); const rows = await operationsApi.getOverviewCurrentHolders(nextSite); setHolderRows(Array.isArray(rows) ? rows : []); } catch (err) { flash(err.message || 'Unable to load holder register for this site.', 'error'); } finally { setBusy(false); } }}><option value="">Select site</option>{(isAdmin ? siteOptions : roleAssignments.filter((r) => r.site_code !== '*').map((r) => r.site_code).filter((v, i, a) => a.indexOf(v) === i)).map((s) => <option key={s} value={s}>{s}</option>)}</select></Field>
            <Field label="Current holder"><select value={holderTypeFilter} onChange={(e) => setHolderTypeFilter(e.target.value)}><option value="all">All holders</option><option value="gc_tl">With GC / TL</option><option value="operations">Operations</option><option value="asset_manager">Asset Manager / Site IT</option><option value="other">Other / in transit</option></select></Field>
            <ReportDateFilter value={holderDateRange} onChange={setHolderDateRange}/>
            <Button tone="secondary" onClick={() => { setHolderDateRange(getReportDateRange('today')); setHolderTypeFilter('all'); setSearch(''); }}>Clear filters</Button>
          </div>
          <div className="ol-simple-table"><table><thead><tr><th>Asset serial</th><th>IMEI</th><th>Site</th><th>Stock state</th><th>Current holder</th><th>GC / TL name</th><th>GC / TL employee ID</th><th>Last HOTO</th><th>Condition</th></tr></thead><tbody>{filteredHolderRows.map((d) => <tr key={d.device_serial}><td className="ol-mono">{d.device_serial}</td><td className="ol-mono">{d.imei_number || '—'}</td><td>{d.site_code}</td><td>{human(d.stock_state || d.owner_department)}</td><td>{d.current_gc_tl_name ? 'With GC / TL' : human(d.current_holder_type || d.owner_department || d.stock_state)}</td><td>{d.current_gc_tl_name || '—'}</td><td>{d.current_gc_tl_employee_id || '—'}</td><td>{when(d.last_hoto_at)}</td><td>{human(d.physical_condition)} / {human(d.functional_condition)}</td></tr>)}{!filteredHolderRows.length && <tr><td colSpan="9"><Empty title="No matching device positions" detail="Adjust the reporting period, holder, site or search filters."/></td></tr>}</tbody></table></div>
        </Panel>
        <div className="ol-two-col">
          <Panel title="Shift custody control" subtitle="Deploy eligible Operations HHDs through Custodian shift sessions and verified HOTO.">
            <div className="ol-form-note">No process-wise or quantity allocation is required. Good and working HHDs become eligible after STO receipt into Operations or confirmed Asset Manager takeover from a previous shift.</div>
            <div className="ol-shortcuts">{nav.filter((n) => ['custody','hoto','sto','movement'].includes(n.id)).map((n) => { const Icon = n.icon; return <button key={n.id} onClick={() => setPage(n.id)}><Icon size={18}/><span>{n.label}</span><ChevronRight size={15}/></button>; })}</div>
          </Panel>
          <Panel title="Site controls" subtitle="Fast access to common operations">
            <div className="ol-shortcuts">{nav.filter((n) => n.id !== 'overview').slice(0, 6).map((n) => { const Icon = n.icon; return <button key={n.id} onClick={() => setPage(n.id)}><Icon size={18}/><span>{n.label}</span><ChevronRight size={15}/></button>; })}</div>
          </Panel>
        </div>
      </>}

      {page === 'inventory' && <>
        <Panel title="Operations device stock" subtitle={`Current device positions recorded for ${site}. Primary assignment and temporary HOTO holder are separate.`} action={<Pill tone="info">{(workspace?.devices || []).length} records</Pill>}>
          <div className="ol-toolbar"><Search size={16}/><ScanInput value={search} onChange={setSearch} placeholder="Scan or search Serial / IMEI / holder / model"/></div>
          <div className="ol-simple-table"><table><thead><tr><th>Asset serial</th><th>IMEI</th><th>Device</th><th>Stock state</th><th>Condition</th><th>Current holder</th></tr></thead><tbody>{(workspace?.devices || []).filter((d) => `${d.serial} ${d.imei} ${d.make} ${d.model} ${d.holder_employee_id}`.toLowerCase().includes(search.toLowerCase())).map((d) => <tr key={d.serial}><td className="ol-mono">{d.serial}</td><td className="ol-mono">{d.imei || '—'}</td><td>{d.make} {d.model}</td><td><Pill tone={d.stock_state === 'available' ? 'success' : d.stock_state === 'assigned' ? 'info' : 'warning'}>{human(d.stock_state)}</Pill></td><td>{human(d.physical_condition)} / {human(d.functional_condition)}</td><td>{d.holder_employee_id || 'Operations stock'} {d.holder_type === 'offroll' && <Pill tone="violet">TL/GC</Pill>}</td></tr>)}</tbody></table>{!(workspace?.devices || []).length && <Empty title="No stock positions" detail="Opening stock must be reconciled before this screen shows inventory."/>}</div>
        </Panel>
      </>}

      {page === 'custody' && <CustodyWorkspace
        site={site}
        profile={profile}
        canCollect={currentRoles.some((r) => r.role_code === 'assigned_employee')}
        canView={can('employee_collection', 'view') || can('inventory', 'view') || can('hoto', 'acknowledge') || can('shift_management', 'view')}
        canDamage={can('inventory', 'reconcile')}
        canRepair={can('inventory', 'repair')}
        onRefresh={() => loadSiteData(site)}
      />}

      {page === 'shift-admin' && can('shift_management', 'manage') && <ShiftAdminWorkspace site={site} onSaved={() => loadSiteData(site)} />}

      {page === 'hoto' && <HotoWizard site={site} canTakeover={can('hoto', 'acknowledge')} onComplete={() => loadSiteData(site)} />}

      {page === 'employees' && can('admin_employees', 'view') && <Panel title="On-roll employee master" subtitle="Maintain active on-roll identities used for authorized Custodian access.">
        {can('admin_employees', 'create') && <form className="ol-form-grid ol-form-compact" onSubmit={createEmployee}>
          <Field label="Employee ID"><input value={employeeForm.employee_id} onChange={(e) => setEmployeeForm({ ...employeeForm, employee_id: e.target.value.toUpperCase() })} required/></Field>
          <Field label="Employee name"><input value={employeeForm.employee_name} onChange={(e) => setEmployeeForm({ ...employeeForm, employee_name: e.target.value })} required/></Field>
          <Field label="Site"><select value={employeeForm.site_code || site} onChange={(e) => setEmployeeForm({ ...employeeForm, site_code: e.target.value })}>{siteOptions.map((s) => <option key={s}>{s}</option>)}</select></Field>          <Field label="Designation"><select value={employeeForm.designation} onChange={(e) => setEmployeeForm({ ...employeeForm, designation: e.target.value })}><option>Lead</option><option>Sr. Lead</option><option>AM</option><option>Asset Manager</option><option>Site Lead</option></select></Field>
          <Field label="Process"><input value={employeeForm.process} onChange={(e) => setEmployeeForm({ ...employeeForm, process: e.target.value })}/></Field>
          <Field label="Work email"><input type="email" value={employeeForm.email} onChange={(e) => setEmployeeForm({ ...employeeForm, email: e.target.value })}/></Field>
          <div className="ol-form-actions"><Button type="submit">Save employee master</Button></div>        </form>}
        <div className="ol-simple-table"><table><thead><tr><th>Employee ID</th><th>Name</th><th>Designation</th><th>Process</th><th>Site</th><th>Status</th><th>Login linked</th></tr></thead><tbody>{employees.map((e) => <tr key={e.employee_id}><td className="ol-mono">{e.employee_id}</td><td>{e.employee_name}</td><td>{e.designation}</td><td>{e.process || '—'}</td><td>{e.site_code}</td><td><Pill tone={e.employment_status === 'active' ? 'success' : 'warning'}>{human(e.employment_status)}</Pill></td><td>{e.linked_user_id ? 'Yes' : 'No'}</td></tr>)}</tbody></table>{!employees.length && <Empty title="No employee records" detail="Add or provision an on-roll employee account before enabling Custodian access."/>}</div>
      </Panel>}
      {page === 'users' && (can('admin_users', 'view') || can('admin_users', 'create') || can('admin_users', 'update')) && <>
        {can('admin_users', 'create') && <Panel title="Create application login ID" subtitle="Only on-roll application users receive individual logins. TL/GC are not provisioned here.">
          <form className="ol-form-grid" onSubmit={createUser}>
            <Field label="Full name"><input value={userForm.full_name} onChange={(e) => setUserForm({ ...userForm, full_name: e.target.value })} required/></Field>            <Field label="Work email"><input type="email" value={userForm.email} onChange={(e) => setUserForm({ ...userForm, email: e.target.value })} required/></Field>
            <Field label="Login ID"><input value={userForm.login_id} onChange={(e) => setUserForm({ ...userForm, login_id: e.target.value })} required/></Field>
            <Field label="Employee ID"><input value={userForm.employee_id} onChange={(e) => setUserForm({ ...userForm, employee_id: e.target.value.toUpperCase() })} placeholder="Required for Operations roles"/></Field>
            <Field label="Role"><select value={userForm.role_code} onChange={(e) => setUserForm({ ...userForm, role_code: e.target.value, site_codes: [], site_code: e.target.value === 'admin' ? '*' : site })}>{roleData.roles.filter((r) => isAdmin || r.role_code !== 'admin').map((r) => <option key={r.role_code} value={r.role_code}>{roleLabel(r)}</option>)}</select></Field>
            <Field label="Assigned site(s)" hint={userForm.role_code === 'assigned_employee' ? 'Custodian accounts use one On-roll Employee Master site.' : 'Select one or more sites. All sites is reserved for Admin.'}><select multiple={userForm.role_code !== 'assigned_employee'} size={Math.min(6, Math.max(3, siteOptions.length))} value={userForm.role_code === 'assigned_employee' ? (userForm.site_codes[0] || userForm.site_code || site) : (userForm.site_codes.length ? userForm.site_codes : [userForm.site_code || site])} onChange={(e) => { const selected = Array.from(e.target.selectedOptions).map((o) => o.value); setUserForm({ ...userForm, site_codes: selected, site_code: selected[0] || '' }); }} required>
              {(userForm.role_code === 'admin' ? ['*'] : siteOptions).map((s) => <option key={s} value={s}>{s === '*' ? 'All sites' : s}</option>)}
            </select></Field>
            <Field label="Designation"><input value={userForm.designation} onChange={(e) => setUserForm({ ...userForm, designation: e.target.value })} placeholder="Lead / Sr. Lead / AM"/></Field>
            <Field label="Process"><input value={userForm.process} onChange={(e) => setUserForm({ ...userForm, process: e.target.value })}/></Field>
            <Field label="Initial password (minimum 6 characters)"><input type="password" minLength={6} maxLength={72} autoComplete="new-password" value={userForm.password} onChange={(e) => setUserForm({ ...userForm, password: e.target.value })} required/></Field>
            <Field label="Confirm initial password"><input type="password" minLength={6} maxLength={72} autoComplete="new-password" value={creatingUserPasswordConfirm} onChange={(e) => setCreatingUserPasswordConfirm(e.target.value)} required/></Field>
            <div className="ol-form-actions"><Button type="submit" disabled={busy}>Create account — no email sent</Button></div>
          </form>
          <div className="ol-form-note">Admin creates and activates this account directly. Share the initial password with the employee through your approved secure channel; the application never stores or displays it.</div>
        </Panel>}
        {editingUser && can('admin_users', 'update') && <Panel title="Edit application account" subtitle="Updates the profile and Auth identity. A new password is optional and will be reset through Supabase Auth.">
          <form className="ol-form-grid" onSubmit={saveUserChanges}>
            <Field label="Full name"><input value={editUserForm.full_name} onChange={(e) => setEditUserForm({ ...editUserForm, full_name: e.target.value })} required/></Field>
            <Field label="Employee ID"><input value={editUserForm.employee_id} onChange={(e) => setEditUserForm({ ...editUserForm, employee_id: e.target.value.toUpperCase() })}/></Field>
            <Field label="Login ID"><input value={editUserForm.login_id} onChange={(e) => setEditUserForm({ ...editUserForm, login_id: e.target.value })} required/></Field>
            <Field label="Email"><input type="email" value={editUserForm.email} onChange={(e) => setEditUserForm({ ...editUserForm, email: e.target.value })} required/></Field>
            <Field label="Designation"><input value={editUserForm.designation} onChange={(e) => setEditUserForm({ ...editUserForm, designation: e.target.value })}/></Field>
            <Field label="Process"><input value={editUserForm.process} onChange={(e) => setEditUserForm({ ...editUserForm, process: e.target.value })}/></Field>
            <Field label="New password (optional, minimum 6 characters)"><input type="password" minLength={6} maxLength={72} autoComplete="new-password" value={editUserForm.password} onChange={(e) => setEditUserForm({ ...editUserForm, password: e.target.value })}/></Field>
            <Field label="Confirm new password"><input type="password" minLength={6} maxLength={72} autoComplete="new-password" value={editUserForm.password_confirm} onChange={(e) => setEditUserForm({ ...editUserForm, password_confirm: e.target.value })}/></Field>
            <div className="ol-form-actions"><Button type="submit" disabled={busy}>Save account changes</Button><Button type="button" tone="secondary" onClick={() => setEditingUser(null)}>Cancel</Button></div>
          </form>
          <div className="ol-form-note">Passwords are write-only. Admins can set a new password, but cannot retrieve the current password.</div>
        </Panel>}
        <Panel title="Application account register" subtitle="Account access and role assignments. HR off-roll workers are stored separately.">
          <div className="ol-simple-table"><table><thead><tr><th>Name</th><th>Employee ID</th><th>Login ID</th><th>Email</th><th>Roles / site</th><th>Status</th><th>Last login</th><th>Actions</th></tr></thead><tbody>{users.map((u) => <tr key={u.user_id}><td><strong>{u.full_name}</strong></td><td>{u.employee_id || '—'}</td><td className="ol-mono">{u.login_id}</td><td>{u.email}</td><td><div className="ol-role-chip-list">{(u.roles || []).map((r) => <span className="ol-role-chip" key={`${r.role_code}:${r.site_code}`}><span>{roleLabel(r)} · {r.site_code}</span>{can('admin_users', 'update') && r.is_active && <button type="button" title="Remove role assignment" onClick={() => revokeUserRole(u.user_id, r.role_code, r.site_code, u.full_name)}>×</button>}</span>)}</div></td><td><Pill tone={u.account_status === 'active' ? 'success' : 'warning'}>{human(u.account_status)}</Pill></td><td>{when(u.last_login_at)}</td><td><div className="ol-actions-inline">{can('admin_users', 'update') && <Button tone="secondary" onClick={() => startEditUser(u)}>Edit</Button>}{can('admin_users', 'deactivate') && u.account_status !== 'deactivated' ? <Button tone="danger" onClick={() => deactivateAccount(u.user_id, u.full_name)}>Deactivate</Button> : null}</div></td></tr>)}</tbody></table>{!users.length && <Empty title="No application users returned" detail="User records will appear once provisioned."/>}</div>
        </Panel>
      </>}

      {page === 'roles' && can('admin_roles', 'view') && <>
        {can('admin_roles', 'create') && <Panel title="Create role" subtitle="Custom roles combine the available permissions and data scopes.">
          <form className="ol-form-grid" onSubmit={createRole}>
            <Field label="Role name"><input value={roleForm.role_name} onChange={(e) => setRoleForm({ ...roleForm, role_name: e.target.value, role_code: e.target.value.toLowerCase().trim().replace(/[^a-z0-9]+/g, '_').replace(/^_|_$/g, '') })} required/></Field>
            <Field label="Role code"><input value={roleForm.role_code} onChange={(e) => setRoleForm({ ...roleForm, role_code: e.target.value })} required/></Field>
            <Field label="Scope type"><select value={roleForm.scope_type} onChange={(e) => setRoleForm({ ...roleForm, scope_type: e.target.value })}><option value="assigned_sites">Assigned sites</option><option value="own_records">Own records</option></select></Field>
            <Field label="Description"><input value={roleForm.description} onChange={(e) => setRoleForm({ ...roleForm, description: e.target.value })}/></Field>
            <div className="ol-form-actions"><Button type="submit">Create role</Button></div>
          </form>
        </Panel>}
        {can('admin_users', 'update') && <Panel title="Assign an additional role" subtitle="Role assignments are site-scoped. Admin is the only role permitted to have global (*) scope.">
          <form className="ol-form-grid ol-form-compact" onSubmit={assignAdditionalRole}>
            <Field label="Application user"><select value={roleAssignmentForm.user_id} onChange={(e) => setRoleAssignmentForm({ ...roleAssignmentForm, user_id: e.target.value })} required><option value="">Select account</option>{users.filter((u) => u.account_status !== 'deactivated').map((u) => <option key={u.user_id} value={u.user_id}>{u.full_name} · {u.login_id}</option>)}</select></Field>
            <Field label="Role"><select value={roleAssignmentForm.role_code} onChange={(e) => setRoleAssignmentForm({ ...roleAssignmentForm, role_code: e.target.value, site_codes: [], site_code: e.target.value === 'admin' ? '*' : site })}>{roleData.roles.filter((r) => isAdmin || r.role_code !== 'admin').map((r) => <option key={r.role_code} value={r.role_code}>{roleName(r.role_code)}</option>)}</select></Field>
            <Field label="Assigned site(s)" hint={roleAssignmentForm.role_code === 'assigned_employee' ? 'Custodian is tied to one On-roll Employee Master site.' : 'Select one or more sites. All sites is only available for Admin.'}><select multiple={roleAssignmentForm.role_code !== 'assigned_employee'} size={Math.min(6, Math.max(3, siteOptions.length))} value={roleAssignmentForm.role_code === 'assigned_employee' ? (roleAssignmentForm.site_codes[0] || roleAssignmentForm.site_code || site) : (roleAssignmentForm.site_codes.length ? roleAssignmentForm.site_codes : [roleAssignmentForm.site_code || site])} onChange={(e) => { const selected = Array.from(e.target.selectedOptions).map((o) => o.value); setRoleAssignmentForm({ ...roleAssignmentForm, site_codes: selected, site_code: selected[0] || '' }); }} required>{(isAdmin && roleAssignmentForm.role_code === 'admin' ? ['*'] : siteOptions).map((s) => <option key={s} value={s}>{s === '*' ? 'All sites' : s}</option>)}</select></Field>
            <div className="ol-form-actions"><Button type="submit" disabled={busy || !roleAssignmentForm.user_id}>Assign role to selected sites</Button></div>
          </form>
        </Panel>}
        <Panel title="Role & User Permission Studio" subtitle="Configure role defaults and individual user exceptions. User overrides are site-scoped and audited.">
          <div className="ol-toolbar">
            <button type="button" className={permissionTab === 'roles' ? 'ol-button ol-button-primary' : 'ol-button ol-button-secondary'} onClick={() => setPermissionTab('roles')}>Role defaults</button>
            <button type="button" className={permissionTab === 'users' ? 'ol-button ol-button-primary' : 'ol-button ol-button-secondary'} onClick={() => setPermissionTab('users')}>User-level access</button>
          </div>
          {permissionTab === 'users' && <>
            <div className="ol-form-grid ol-form-compact">
              <Field label="Select application user"><select value={permissionUser} onChange={async (e) => { setPermissionUser(e.target.value); await loadUserOverrides(e.target.value); }}><option value="">Choose user</option>{users.filter((u) => u.account_status === 'active').map((u) => <option key={u.user_id} value={u.user_id}>{u.full_name} · {u.login_id}</option>)}</select></Field>
              <Field label="Override site scope"><select value={permissionSite} onChange={setPermissionSite}><option value="*">All assigned sites (global override)</option>{siteOptions.map((s) => <option key={s} value={s}>{s}</option>)}</select></Field>
            </div>
            <div className="ol-form-note">Inherit uses the role default. Allow grants an exception within the user's assigned-site boundary. Deny blocks the action for this user and site. Every change requires a reason.</div>
            {permissionUser && <div className="ol-permission-groups">
              {roleData.permissions.filter((p) => p.module_code !== 'distribution').map((p) => {
                const override = userOverrides.find((x) => x.permission_code === p.permission_code && x.site_code === permissionSite);
                const mode = override?.override_mode || 'inherit';
                return <div className="ol-permission-row" key={p.permission_code}>
                  <div><strong>{p.module_name} · {p.action_name}</strong><small>{p.permission_code} · Role default: {selectedPermissionRoles.length ? selectedPermissionRoles.map((r) => `${roleName(r.role_code)} (${roleData.role_permissions.some((g) => g.role_code === r.role_code && g.permission_code === p.permission_code && g.is_allowed) ? 'Allow' : 'Deny'})`).join(', ') : 'No active role for this scope'}</small></div>
                  <div className="ol-access-choice" role="group" aria-label={`Access override for ${p.module_name} ${p.action_name}`}>
                    {[
                      { value: 'inherit', title: 'Inherit role', detail: 'Use role defaults', symbol: '↳' },
                      { value: 'allow', title: 'Allow user', detail: 'Grant this permission', symbol: '✓' },
                      { value: 'deny', title: 'Deny user', detail: 'Block this permission', symbol: '⊘' },
                    ].map((choice) => (
                      <button key={choice.value} type="button"
                        className={`ol-access-tile ${mode === choice.value ? `is-selected is-${choice.value}` : ''}`}
                        aria-pressed={mode === choice.value}
                        disabled={!can('admin_roles','manage_permissions') || overrideLoading}
                        onClick={() => { if (mode !== choice.value) saveUserOverride(p.permission_code, choice.value); }}>
                        <span className="ol-access-tile-mark">{choice.symbol}</span>
                        <span className="ol-access-tile-copy"><strong>{choice.title}</strong><small>{choice.detail}</small></span>
                        <span className="ol-access-tile-radio">{mode === choice.value ? 'Selected' : ''}</span>
                      </button>
                    ))}
                  </div>
                </div>;
              })}
            </div>}
          </>}
          {permissionTab === 'roles' && <>

          <div className="ol-toolbar"><label>Role<select value={selectedRole} onChange={(e) => setSelectedRole(e.target.value)}>{roleData.roles.filter((r) => isAdmin || r.role_code !== 'admin').map((r) => <option key={r.role_code} value={r.role_code}>{roleName(r.role_code)}</option>)}</select></label></div>
          <div className="ol-permission-groups">{roleData.permissions.filter((p) => p.module_code !== 'distribution').map((p) => {
            const grant = selectedRoleGrants[p.permission_code] || { permission_code: p.permission_code, is_allowed: false, data_scope: 'assigned_sites' };
            return <div className="ol-permission-row" key={p.permission_code}><div><strong>{p.module_name} · {p.action_name}</strong><small>{p.permission_code} — {p.description}</small></div><label className="ol-toggle"><input type="checkbox" checked={!!grant.is_allowed} onChange={(e) => savePermission(grant, e.target.checked, grant.data_scope)} disabled={!can('admin_roles', 'manage_permissions')}/><span/></label><select value={grant.data_scope || 'assigned_sites'} onChange={(e) => savePermission(grant, !!grant.is_allowed, e.target.value)} disabled={!grant.is_allowed || !can('admin_roles', 'manage_permissions')}><option value="own">Own records</option><option value="assigned_sites">Assigned sites</option><option value="all_sites">All sites</option></select></div>;
          })}</div>
          </>}
        </Panel>
      </>}

      {page === 'hr' && <>
        <div className="ol-hr-status"><FileClock size={21}/><div><strong>HR Google Sheet · Source of truth</strong><span>TL/GC identities are read-only in this application. No off-roll login accounts are created. {latestSuccessfulHrRun ? `Latest successful HR sync: ${when(latestSuccessfulHrRun.completed_at || latestSuccessfulHrRun.started_at)} · ${fmt(latestSuccessfulHrRun.received_rows)} rows received.` : "Latest successful HR sync time is unavailable for this account."}</span></div><Pill tone="info">Scheduled Apps Script sync</Pill></div>
        <Panel title="TL / GC master" subtitle="Only active and site-matched HR rows are eligible for new HOTO.">
          <div className="ol-simple-table"><table><thead><tr><th>Employee ID</th><th>Valinor ID</th><th>Name</th><th>Type</th><th>Site</th><th>Process</th><th>Status</th><th>Record last updated</th></tr></thead><tbody>{offrollWorkers.map((w) => <tr key={w.employee_id}><td className="ol-mono">{w.employee_id}</td><td className="ol-mono">{w.valinor_id || '—'}</td><td>{w.employee_name}</td><td><Pill tone={w.worker_type === 'TL' ? 'violet' : 'info'}>{w.worker_type}</Pill></td><td>{w.site_code}</td><td>{w.process || '—'}</td><td><Pill tone={w.employment_status === 'active' ? 'success' : 'warning'}>{human(w.employment_status)}</Pill></td><td>{when(w.last_synced_at)}</td></tr>)}</tbody></table>{!offrollWorkers.length && <Empty title="No HR workers synchronized" detail="Run the Apps Script HR sync after configuring the HR spreadsheet and webhook secret."/>}</div>
        </Panel>
        {isAdmin && <Panel title="HR synchronization runs" subtitle="Last sync results and row counts."><div className="ol-simple-table"><table><thead><tr><th>Started</th><th>Status</th><th>Received</th><th>Inserted</th><th>Updated</th><th>Deactivated</th><th>Message</th></tr></thead><tbody>{hrRuns.map((r) => <tr key={r.id}><td>{when(r.started_at)}</td><td><Pill tone={r.status === 'success' ? 'success' : r.status === 'failed' ? 'danger' : 'warning'}>{human(r.status)}</Pill></td><td>{r.received_rows}</td><td>{r.inserted_rows}</td><td>{r.updated_rows}</td><td>{r.deactivated_rows}</td><td>{r.message}</td></tr>)}</tbody></table>{!hrRuns.length && <Empty title="No sync history" detail="A successful HR Sheet synchronization will be logged here."/>}</div></Panel>}
      </>}

      {page === 'audit' && <Panel title="Audit & activity" subtitle="Administrative, identity, custody and inventory changes. Records are read-only and retained for traceability." action={<Pill tone="info">{auditRows.length} events</Pill>}>
        <div className="ol-toolbar"><Search size={16}/><input placeholder="Search action, entity, ID or reason" value={search} onChange={(e) => setSearch(e.target.value)}/></div>
        <div className="ol-simple-table"><table><thead><tr><th>Date/time</th><th>Action</th><th>Entity</th><th>Entity ID</th><th>Site</th><th>Reason</th><th>Actor</th></tr></thead><tbody>{auditRows.filter((a) => `${a.action_code} ${a.entity_type} ${a.entity_id} ${a.reason} ${a.site_code}`.toLowerCase().includes(search.toLowerCase())).map((a) => <tr key={a.id}><td>{when(a.created_at)}</td><td><Pill tone="info">{a.action_code}</Pill></td><td>{a.entity_type}</td><td className="ol-mono">{a.entity_id || '—'}</td><td>{a.site_code || 'All sites'}</td><td>{a.reason || '—'}</td><td className="ol-mono">{String(a.actor_user_id || '').slice(0, 8) || 'System'}</td></tr>)}</tbody></table>{!auditRows.length && <Empty title="No audit events returned" detail="Events will appear as users, custody sessions, reconciliations and HOTO transactions are recorded."/>}</div>
      </Panel>}

      {page === 'reconcile' && <><Panel title="Opening stock reconciliation" subtitle="Use this only during a controlled physical opening-stock count. It writes an audited position and movement event.">
        <form className="ol-form-grid" onSubmit={reconcilePosition}>
          <Field label="Scan device Serial / unique IMEI"><ScanInput value={reconcileForm.device_serial} onChange={(value) => setReconcileForm((x) => ({ ...x, device_serial: value }))} required/></Field>
          <Field label="Site"><select value={reconcileForm.site_code || site} onChange={(e) => setReconcileForm({ ...reconcileForm, site_code: e.target.value })}>{siteOptions.map((s) => <option key={s}>{s}</option>)}</select></Field>
          <Field label="Current owner department"><select value={reconcileForm.owner_department} onChange={(e) => setReconcileForm({ ...reconcileForm, owner_department: e.target.value })}>{['operations','superstore','in_transit','vendor'].map((v) => <option key={v}>{v}</option>)}</select></Field>
          <Field label="Stock state"><select value={reconcileForm.stock_state} onChange={(e) => setReconcileForm({ ...reconcileForm, stock_state: e.target.value })}>{['available','in_transit','quarantined','maintenance','lost','retired','reconciliation_removed'].map((v) => <option key={v} value={v}>{human(v)}</option>)}</select></Field>
          <Field label="Physical condition"><select value={reconcileForm.physical_condition} onChange={(e) => setReconcileForm({ ...reconcileForm, physical_condition: e.target.value })}><option value="good">Good</option><option value="damaged">Damaged</option><option value="unknown">Unknown</option></select></Field>
          <Field label="Functional condition"><select value={reconcileForm.functional_condition} onChange={(e) => setReconcileForm({ ...reconcileForm, functional_condition: e.target.value })}><option value="working">Working</option><option value="not_working">Not Working</option><option value="unknown">Unknown</option></select></Field>
          <Field label="Reconciliation reason"><input value={reconcileForm.reason} onChange={(e) => setReconcileForm({ ...reconcileForm, reason: e.target.value })} required/></Field>
          <div className="ol-form-actions"><Button type="submit" disabled={busy}>Save audited opening position</Button></div>
        </form>
        <div className="ol-form-note">Removal is blocked for assigned/held devices, open HOTO, STO, repair cases, active Custodian verification or in-transit stock. Removed devices stay in the master and audit history but disappear from active inventory. Damaged/quarantined HHDs can move to Site IT only for repair against an STO.</div>
      </Panel>
      <Panel title="Inventory reconciliation history" subtitle="Audited opening-stock additions, corrections and removals. Historical rows are retained even when a device is excluded from active inventory." action={<Button tone="secondary" onClick={loadReconciliationHistory} disabled={reconciliationHistoryLoading}>Refresh history</Button>}>
        <div className="ol-toolbar">
          <ScanInput value={reconciliationHistorySearch} onChange={setReconciliationHistorySearch} placeholder="Search serial / IMEI / reason"/>
          <Button tone="secondary" onClick={loadReconciliationHistory} disabled={reconciliationHistoryLoading}>Search</Button>
          <span className="ol-muted">{reconciliationHistory.length} events</span>
        </div>
        <div className="ol-simple-table"><table><thead><tr><th>Date/time</th><th>Serial</th><th>IMEI</th><th>Action</th><th>Previous position</th><th>New position</th><th>Reason</th><th>Actor</th></tr></thead><tbody>
          {reconciliationHistory.map((r) => <tr key={r.id}><td>{when(r.performed_at)}</td><td className="ol-mono">{r.device_serial}</td><td className="ol-mono">{r.imei_number || '—'}</td><td><Pill tone={r.event_type === 'inventory_reconciliation_removed' ? 'danger' : 'info'}>{human(r.event_type)}</Pill></td><td>{r.metadata?.previous_position ? `${human(r.metadata.previous_position.owner_department)} / ${human(r.metadata.previous_position.stock_state)}` : r.from_department || '—'}</td><td>{r.metadata?.new_position ? `${human(r.metadata.new_position.owner_department)} / ${human(r.metadata.new_position.stock_state)}` : r.to_department || '—'}</td><td>{r.reason || '—'}</td><td>{r.performed_by_name || (r.performed_by ? String(r.performed_by).slice(0,8) : 'System')}</td></tr>)}
          {!reconciliationHistory.length && !reconciliationHistoryLoading && <tr><td colSpan={8}>No reconciliation history found.</td></tr>}
        </tbody></table></div>
      </Panel>
      <Panel title="Operations condition / repair reconciliation" subtitle="Use after inspection or repair to update condition of an unheld Operations device. This does not change site, owner department or holder.">
        <form className="ol-form-grid" onSubmit={updateOperationsCondition}>
          <Field label="Scan device Serial / unique IMEI"><ScanInput value={conditionForm.device_serial} onChange={(value) => setConditionForm((x) => ({ ...x, device_serial: value }))} required/></Field>
          <Field label="Site"><select value={conditionForm.site_code || site} onChange={(e) => setConditionForm((x) => ({ ...x, site_code: e.target.value }))}>{siteOptions.map((s) => <option key={s}>{s}</option>)}</select></Field>
          <Field label="Physical Condition"><select value={conditionForm.physical_condition} onChange={(e) => setConditionForm((x) => ({ ...x, physical_condition: e.target.value, physical_condition_detail: e.target.value === 'good' ? '' : x.physical_condition_detail }))}><option value="good">Good</option><option value="damaged">Damage</option></select></Field>
          <Field label="Functional Condition"><select value={conditionForm.functional_condition} onChange={(e) => setConditionForm((x) => ({ ...x, functional_condition: e.target.value, functional_condition_detail: e.target.value === 'working' ? '' : x.functional_condition_detail }))}><option value="working">Working</option><option value="not_working">Non-working</option></select></Field>
          {conditionForm.physical_condition === 'damaged' && <Field label="Detailed Damage Condition"><select required value={conditionForm.physical_condition_detail} onChange={(e) => setConditionForm((x) => ({ ...x, physical_condition_detail: e.target.value }))}><option value="">Select damage type</option>{['Screen/display damaged','Body/casing damaged','Button/key damaged','Charging port damaged','Battery physically damaged','Connector/cover damaged','Other physical damage'].map((v) => <option key={v}>{v}</option>)}</select></Field>}
          {conditionForm.functional_condition === 'not_working' && <Field label="Detailed Functional Condition"><select required value={conditionForm.functional_condition_detail} onChange={(e) => setConditionForm((x) => ({ ...x, functional_condition_detail: e.target.value }))}><option value="">Select failure type</option>{['Not powering on','Display not working','Scanner not working','Charging not working','Battery issue','Button/key not working','Connectivity issue','Intermittent functioning','Other functional issue'].map((v) => <option key={v}>{v}</option>)}</select></Field>}
          <Field label="Repair / inspection remarks"><input value={conditionForm.reason} onChange={(e) => setConditionForm((x) => ({ ...x, reason: e.target.value }))} required placeholder="Enter test result or repair reference"/></Field>
          <div className="ol-form-actions"><Button type="submit" disabled={busy}>Save condition assessment</Button></div>
        </form>
        <div className="ol-form-note">Only unheld Operations stock in Available or Quarantined state can be updated. Non-working remains Quarantined; Working returns to Available. Assigned, in-transit, lost, retired and maintenance devices are not changed.</div>
      </Panel></>}


      {page === 'sto' && <StockControlWorkspace
        site={site}
        sites={siteOptions}
        roleAssignments={roleAssignments}
        can={can}
        flash={flash}
        onRefresh={() => loadSiteData(site)}
      />}

      {page === 'condition-dashboard' && <div>
        <Panel title="Weekly device condition changes" subtitle="Physical and functional condition changes captured from device stock-position updates.">
          <div className="ol-condition-toolbar">
            <Field label="Reporting window"><select value={conditionRange} onChange={(e) => setConditionRange(e.target.value)}><option value="7">Last 7 days</option><option value="28">Last 28 days</option><option value="56">Last 8 weeks</option><option value="90">Last 90 days</option></select></Field>
            <Field label="Search Serial / IMEI / remarks"><input value={conditionSearch} onChange={(e) => setConditionSearch(e.target.value)} placeholder="Search device or remarks"/></Field>
            <Button tone="secondary" onClick={loadConditionDashboard} disabled={conditionLoading}>{conditionLoading ? 'Loading…' : 'Refresh dashboard'}</Button>
          </div>
          <div className="ol-metric-grid">
            <Metric title="Condition change events" value={fmt(conditionDashboard?.summary?.total_changes)} note="Actual status-change events" icon={Activity} tone="blue"/>
            <Metric title="Devices affected" value={fmt(conditionDashboard?.summary?.devices_affected)} note="Unique device serials" icon={Boxes} tone="violet"/>
            <Metric title="Physical changes" value={fmt(conditionDashboard?.summary?.physical_changes)} note="Good / damaged transitions" icon={Wrench} tone="amber"/>
            <Metric title="Functional changes" value={fmt(conditionDashboard?.summary?.functional_changes)} note="Working / not working transitions" icon={BadgeCheck} tone="red"/>
          </div>
          <div className="ol-two-col">
            <Panel title="Week-by-week trend" subtitle="A single event can change physical condition, functional condition, or both.">
              <div className="ol-weekly-list">{(conditionDashboard?.weekly || []).map((w) => <div className="ol-weekly-row" key={w.week_start}>
                <div className="ol-weekly-meta"><strong>Week of {new Date(w.week_start).toLocaleDateString('en-IN',{day:'2-digit',month:'short',year:'numeric'})}</strong><span>{fmt(w.total_changes)} events</span></div>
                <div className="ol-weekly-track"><span style={{ width: `${Math.max(4,(Number(w.total_changes||0)/maxWeeklyChanges)*100)}%` }}/></div>
                <small>Physical {fmt(w.physical_changes)} · Functional {fmt(w.functional_changes)} · Devices {fmt(w.devices_affected)}</small>
              </div>)}
              {!(conditionDashboard?.weekly || []).length && <Empty title="No condition changes in this period" detail="A change is recorded when physical or functional condition changes from its previous value."/>}</div>
            </Panel>
            <Panel title="Devices with most changes" subtitle="Current position and change counts within the selected reporting window.">
              <div className="ol-simple-table"><table><thead><tr><th>Asset serial</th><th>IMEI</th><th>Total</th><th>Physical</th><th>Functional</th><th>Current status</th></tr></thead><tbody>{(conditionDashboard?.devices || []).map((d) => <tr key={d.device_serial}><td className="ol-mono">{d.device_serial}</td><td className="ol-mono">{d.imei || '—'}</td><td><strong>{d.total_changes}</strong></td><td>{d.physical_changes}</td><td>{d.functional_changes}</td><td>{human(d.current_physical_condition)} / {human(d.current_functional_condition)}<small>{human(d.current_stock_state)}</small></td></tr>)}</tbody></table>{!(conditionDashboard?.devices || []).length && <Empty title="No device change records" detail="Affected devices will appear here when a condition changes."/>}</div>
            </Panel>
          </div>
        </Panel>
        <Panel title="Line-level condition change history" subtitle="Each condition transition includes previous and new state, date/time, remarks, actor and reference.">
          <div className="ol-simple-table"><table><thead><tr><th>Date / time</th><th>Asset serial / IMEI</th><th>Change</th><th>Physical condition</th><th>Functional condition</th><th>Remarks</th><th>Changed by</th><th>Reference</th></tr></thead><tbody>{(conditionDashboard?.details || []).map((d) => <tr key={d.id}><td>{when(d.changed_at)}</td><td className="ol-mono">{d.device_serial}<small>{d.imei || '—'}</small></td><td><Pill tone="info">{human(d.change_kind)}</Pill></td><td>{human(d.previous_physical_condition)} → <strong>{human(d.physical_condition)}</strong></td><td>{human(d.previous_functional_condition)} → <strong>{human(d.functional_condition)}</strong></td><td className="ol-change-detail">{d.remarks || '—'}</td><td>{d.changed_by_name || (d.changed_by ? String(d.changed_by).slice(0,8) : 'System')}</td><td>{d.reference_type || '—'} {d.reference_id || ''}</td></tr>)}</tbody></table>{!(conditionDashboard?.details || []).length && <Empty title="No line-level status changes" detail="Change records will appear here with before/after condition and remarks."/>}</div>
        </Panel>
      </div>}

      {page === 'hoto-report' && <div>
        <Panel title="Shift-wise HHD deployment report" subtitle="Historical HOTO transactions grouped by shift and GC/TL. Shift dates come from the recorded HOTO transaction; no shift is inferred from timestamps." action={<div className="ol-actions-inline"><Pill tone="info">{filteredHotoReportRows.length} transactions</Pill><Button tone="secondary" onClick={exportHotoDeploymentReport} disabled={!filteredHotoReportRows.length}><Download size={15}/> Export CSV</Button><Button tone="secondary" onClick={loadHotoDeploymentReport} disabled={hotoReportLoading}><RefreshCw size={15}/> {hotoReportLoading ? 'Loading…' : 'Refresh'}</Button></div>}>
          <div className="ol-holder-filters">
            <ReportDateFilter value={hotoReportDateRange} onChange={setHotoReportDateRange}/>
            <Field label="Shift"><select value={hotoReportShift} onChange={(e) => setHotoReportShift(e.target.value)}><option value="all">All shifts</option><option value="A">Shift A</option><option value="B">Shift B</option><option value="C">Shift C</option></select></Field>
            <Field label="Transaction status"><select value={hotoReportEventFilter} onChange={(e) => setHotoReportEventFilter(e.target.value)}><option value="all">Handover / Takeover / Pending</option><option value="handover">Handover</option><option value="takeover">Takeover</option><option value="pending">Pending</option></select></Field>
            <label className="ol-holder-search"><span>Search GC/TL / HHD / Employee ID</span><div className="ol-toolbar"><Search size={16}/><input value={hotoReportSearch} onChange={(e) => setHotoReportSearch(e.target.value)} placeholder="Search name, ID, serial or event"/></div></label>
            <Button tone="secondary" onClick={() => { setHotoReportDateRange(getReportDateRange('today')); setHotoReportShift('all'); setHotoReportEventFilter('all'); setHotoReportSearch(''); }}>Clear filters</Button>
          </div>
          <div className="ol-metric-grid ol-hoto-kpi-grid">
            <Metric title="Total HHDs" value={totalOperationsHhds == null ? '—' : fmt(totalOperationsHhds)} note="Available with Operations" icon={Smartphone} tone="blue"/>
            <Metric title="Unique HHDs Handed Over" value={fmt(handedOverHhdCount)} note="Distinct device serials handed over in selected filters" icon={ArrowLeftRight} tone="violet"/>
            <Metric title="Unique HHDs Taken Over" value={fmt(takenOverHhdCount)} note="Distinct device serials taken over / returned in selected filters" icon={CheckCircle2} tone="amber"/>
            <Metric title="Unique Pending HHDs" value={fmt(pendingHhdCount)} note="Distinct handed-over devices without a takeover in selected filters" icon={Clock3} tone="blue"/>
          </div>
          <div className="ol-hoto-transaction-summary">
            <strong>Transaction Summary</strong>
            <span>Total Transactions <b>{fmt(filteredHotoReportRows.length)}</b></span>
            <span>Handover Transactions <b>{fmt(handedOverHhdCount)}</b></span>
            <span>Takeover Transactions <b>{fmt(takenOverHhdCount)}</b></span>
            <span>Unique GC/TL Holders <b>{fmt(uniqueGcTlHolders)}</b></span>
          </div>
          <Panel title="Shift-wise Summary" subtitle="Consolidated activity for each business date and shift. HHD count is unique serials within the shift.">
            <div className="ol-simple-table"><table><thead><tr><th>Shift date</th><th>Shift</th><th>Unique HHDs</th><th>Handovers</th><th>Takeovers</th><th>Pending (count difference)</th></tr></thead><tbody>{shiftWiseSummaryRows.map((g) => <tr key={g.date + '-' + g.shift}><td>{g.date}</td><td><Pill tone="info">Shift {g.shift}</Pill></td><td><strong>{g.devices.size}</strong></td><td>{g.handovers}</td><td>{g.takeovers}</td><td>{g.handovers-g.takeovers}</td></tr>)}{!shiftWiseSummaryRows.length && <tr><td colSpan="6"><Empty title="No shift summary available" detail="Change the date or shift filters, or refresh after new HOTO activity."/></td></tr>}</tbody></table></div>
          </Panel>
          <Panel title="HHD-level deployment and takeover history" subtitle="Each row is one recorded HOTO event, with device serial, IMEI where available, GC/TL identity, shift and exact transaction timestamp.">
            <div className="ol-simple-table"><table><thead><tr><th>Shift date</th><th>Shift</th><th>HOTO date/time</th><th>Event</th><th>HHD serial</th><th>IMEI</th><th>Physical condition</th><th>Physical damage detail</th><th>Functional condition</th><th>Functional failure detail</th><th>GC / TL name</th><th>Employee ID</th><th>Valinor ID</th><th>Scanned ID</th><th>Sub Cost Center</th><th>Process</th><th>From → To</th><th>Validation / override</th></tr></thead><tbody>{pagedHotoHistoryRows.map((r) => {
              const takeover = isHotoTakeover(r);
              const gcName = takeover ? r.from_holder_name : r.to_holder_name;
              const gcId = takeover ? r.from_holder_employee_id : r.to_holder_employee_id;
              const gcValinorId = gcValinorIdForRow(r);
              const device = holderBySerial.get(String(r.device_serial || '').toUpperCase());
              return <tr key={r.id}><td>{r.shift_date || r.shift_business_date || '—'}</td><td><Pill tone="info">Shift {r.shift_code || '—'}</Pill></td><td>{when(r.performed_at)}</td><td><Pill tone={takeover ? 'warning' : 'success'}>{human(r.transaction_type)}</Pill></td><td className="ol-mono">{r.device_serial}</td><td className="ol-mono">{device?.imei_number || '—'}</td><td><Pill tone={r.physical_condition === 'damaged' ? 'warning' : 'success'}>{r.physical_condition ? human(r.physical_condition) : 'Not recorded'}</Pill></td><td>{r.physical_condition_detail || 'Not recorded'}</td><td><Pill tone={r.functional_condition === 'not_working' ? 'danger' : 'success'}>{r.functional_condition ? human(r.functional_condition) : 'Not recorded'}</Pill></td><td>{r.functional_condition_detail || 'Not recorded'}</td><td>{gcName || 'Not recorded'}</td><td className="ol-mono">{gcEmployeeIdForRow(r)}</td><td className="ol-mono">{gcOfficialValinorIdForRow(r) || 'Not mapped'}</td><td className="ol-mono">{gcValinorIdForRow(r) || 'Not captured'}</td><td>{r.sub_cost_center || '—'}</td><td>{r.process || 'Unmapped / Mapping Required'}</td><td>{r.from_holder_name || r.from_holder_employee_id || human(r.from_holder_type)} → {r.to_holder_name || r.to_holder_employee_id || human(r.to_holder_type)}</td><td>{r.worker_validation_source || '—'}{r.manual_override_reason ? <small>{r.manual_override_reason}</small> : ''}</td></tr>;
            })}{!filteredHotoReportRows.length && <tr><td colSpan="18"><Empty title={hotoReportLoading ? 'Loading HOTO history' : 'No matching HOTO transactions'} detail="Try another date range, shift or search term."/></td></tr>}</tbody></table></div>
            <div className="ol-hoto-pagination"><span>{pageRange(hotoHistoryPage, filteredHotoReportRows.length, hotoHistoryPageCount)}</span><div><Button tone="secondary" disabled={hotoHistoryPage <= 1} onClick={() => setHotoHistoryPage((p) => Math.max(1,p-1))}>Previous</Button><Button tone="secondary" disabled={hotoHistoryPage >= hotoHistoryPageCount} onClick={() => setHotoHistoryPage((p) => Math.min(hotoHistoryPageCount,p+1))}>Next</Button></div></div>
          </Panel>
          <Panel title="Shift-wise summary" subtitle="One row per shift date, shift code and GC/TL identity. Device count is unique HHD serials in that group.">
            <div className="ol-simple-table"><table><thead><tr><th>Shift date</th><th>Shift</th><th>GC / TL name</th><th>Employee ID</th><th>Valinor ID</th><th>Scanned ID</th><th>Sub Cost Center</th><th>Process</th><th>Unique HHDs</th><th>Handovers</th><th>Takeovers</th></tr></thead><tbody>{pagedHotoSummaryRows.map((g) => <tr key={[g.date,g.shift,g.gcId].join('-')}><td>{g.date}</td><td><Pill tone="info">Shift {g.shift}</Pill></td><td>{g.gcName}</td><td className="ol-mono">{g.gcId}</td><td className="ol-mono">{g.officialValinorId === '—' ? 'Not mapped' : g.officialValinorId}</td><td className="ol-mono">{g.gcValinorId === '—' ? 'Not captured' : g.gcValinorId}</td><td>{g.subCostCenter || '—'}</td><td>{g.process || 'Unmapped / Mapping Required'}</td><td><strong>{g.devices.size}</strong></td><td>{g.handovers}</td><td>{g.takeovers}</td></tr>)}{!hotoSummaryRows.length && <tr><td colSpan="12"><Empty title={hotoReportLoading ? 'Loading HOTO history' : 'No HOTO transactions found'} detail="Change the date or shift filters, or refresh after new HOTO activity."/></td></tr>}</tbody></table></div>
            <div className="ol-hoto-pagination"><span>{pageRange(hotoSummaryPage, hotoSummaryRows.length, hotoSummaryPageCount)}</span><div><Button tone="secondary" disabled={hotoSummaryPage <= 1} onClick={() => setHotoSummaryPage((p) => Math.max(1,p-1))}>Previous</Button><Button tone="secondary" disabled={hotoSummaryPage >= hotoSummaryPageCount} onClick={() => setHotoSummaryPage((p) => Math.min(hotoSummaryPageCount,p+1))}>Next</Button></div></div>
          </Panel>
          
        </Panel>
      </div>}

      {page === 'process-wise-hhd-report' && can('hoto', 'view') && <ProcessWiseDeploymentReport site={site} />}

      {page === 'movement' && <Panel title="IMEI-level device movement ledger" subtitle="Chronological movement history with date, event and search filters. Default view: last 7 days." action={<Button tone="secondary" onClick={exportMovementLedger} disabled={busy || movementLoading}><Download size={15}/> Export filtered report</Button>}>
        <div className="ol-toolbar">
          <select value={movementDatePreset} onChange={(e) => {
            const preset = e.target.value; setMovementDatePreset(preset);
            const today = kolkataDateKey();
            if (preset === 'today') { setMovementFromDate(today); setMovementToDate(today); }
            else if (preset === 'yesterday') { const d = shiftDateKey(today, -1); setMovementFromDate(d); setMovementToDate(d); }
            else if (preset === '7d') { setMovementFromDate(shiftDateKey(today, -6)); setMovementToDate(today); }
            else if (preset === '30d') { setMovementFromDate(shiftDateKey(today, -29)); setMovementToDate(today); }
          }}>
            <option value="today">Today</option><option value="yesterday">Yesterday</option><option value="7d">Last 7 days</option><option value="30d">Last 30 days</option><option value="custom">Custom range</option>
          </select>
          {movementDatePreset === 'custom' && <>
            <input type="date" value={movementFromDate} onChange={(e) => setMovementFromDate(e.target.value)} aria-label="From date"/>
            <input type="date" value={movementToDate} onChange={(e) => setMovementToDate(e.target.value)} aria-label="To date"/>
          </>}
          <select value={movementEventFilter} onChange={(e) => setMovementEventFilter(e.target.value)} aria-label="Event filter">
            <option value="all">All events</option><option value="hoto">HOTO</option><option value="custodian_verification">Custodian Verification</option><option value="sto">STO</option><option value="condition_change">Condition Change</option><option value="reconciliation">Reconciliation</option>
          </select>
        </div>
        <div className="ol-toolbar">
          <Search size={16}/><ScanInput value={movementSearch} onChange={setMovementSearch} placeholder="Search Serial / IMEI / reference ID"/>
          <Button tone="secondary" onClick={() => setMovementAppliedSearch(movementSearch.trim())} disabled={movementLoading}><Search size={15}/> Search ledger</Button>
          <span className="ol-muted">{movementRows.length.toLocaleString('en-IN')} records loaded</span>
        </div>
        <div className="ol-simple-table"><table><thead><tr><th>Date/time</th><th>Asset Serial</th><th>IMEI</th><th>Event</th><th>From</th><th>To</th><th>Condition</th><th>Change details</th><th>Reference</th><th>Performed by</th></tr></thead><tbody>{movementRows.map((m) => <tr key={m.id}><td>{when(m.performed_at)}</td><td className="ol-mono">{m.device_serial}</td><td className="ol-mono">{m.imei_number || '—'}</td><td><Pill tone="info">{human(m.event_type)}</Pill></td><td>{m.from_department || m.from_holder_id || '—'}</td><td>{m.to_department || m.to_holder_id || '—'}</td><td>{human(m.physical_condition)} / {human(m.functional_condition)}</td><td className="ol-change-detail">{Object.entries(m.metadata || {}).map(([key, value]) => `${human(key)}: ${typeof value === 'object' ? JSON.stringify(value) : String(value)}`).join(' · ') || m.notes || '—'}</td><td>{m.reference_type || '—'} {m.reference_id || ''}</td><td>{m.performed_by_name || (m.performed_by ? String(m.performed_by).slice(0, 8) : 'System')}</td></tr>)}</tbody></table>{!movementRows.length && !movementLoading && <Empty title="No movement history" detail="No events match the selected dates and filters."/>}</div>
        <div className="ol-toolbar" style={{justifyContent:'center', marginTop:12}}>
          {movementLoading && <span className="ol-muted">Loading movement history…</span>}
          {!movementLoading && movementHasMore && <Button tone="secondary" onClick={() => loadMovementPage({ append: true })}>Load more historical records</Button>}
          {!movementLoading && !movementHasMore && movementRows.length > 0 && <span className="ol-muted">All matching records loaded for this date range.</span>}
        </div>
      </Panel>}

      <footer className="ol-footer"><span>HHD Control · Release 2</span><span>Backend authorization active · {site}</span></footer>
    </main>
  </div>;
}