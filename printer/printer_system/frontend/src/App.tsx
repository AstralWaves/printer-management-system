import {
  Activity, AlertCircle, ArrowDownToLine, BarChart3, Check,
  CircleHelp, Clock3, Cpu, FileClock, FileUp, LayoutDashboard, LogOut,
  Menu, Moon, Printer, RefreshCw, Search, Settings, Shield, Sun, Users,
  Workflow, X,
} from "lucide-react";
import {
  Bar, BarChart, CartesianGrid, Cell, Line, LineChart, Pie, PieChart,
  ResponsiveContainer, Tooltip, XAxis, YAxis,
} from "recharts";
import {
  createContext, FormEvent, ReactNode, useContext, useEffect, useMemo,
  useState,
} from "react";
import {
  Link, Navigate, NavLink, Route, Routes, useLocation, useNavigate,
} from "react-router-dom";
import {
  api, Dashboard, HistoryJob, PrintJob, Printer as PrinterType, ProcessInfo,
  Quota, ScheduleResult, setCsrfToken, User,
} from "./api";

type AuthValue = {
  user: User | null;
  loading: boolean;
  login: (username: string, password: string) => Promise<void>;
  logout: () => Promise<void>;
};

const AuthContext = createContext<AuthValue | null>(null);

function useAuth() {
  const auth = useContext(AuthContext);
  if (!auth) throw new Error("AuthProvider is missing.");
  return auth;
}

function AuthProvider({ children }: { children: ReactNode }) {
  const [user, setUser] = useState<User | null>(null);
  const [loading, setLoading] = useState(true);

  useEffect(() => {
    api<{ user: User; csrf_token: string }>("/auth/me")
      .then(({ user: current, csrf_token }) => {
        setCsrfToken(csrf_token);
        setUser(current);
      })
      .catch(() => setUser(null))
      .finally(() => setLoading(false));
  }, []);

  async function login(username: string, password: string) {
    const result = await api<{ user: User; csrf_token: string }>("/auth/login", {
      method: "POST",
      body: JSON.stringify({ username, password }),
    });
    setCsrfToken(result.csrf_token);
    setUser(result.user);
  }

  async function logout() {
    try {
      await api("/auth/logout", { method: "POST" });
    } finally {
      setCsrfToken("");
      setUser(null);
    }
  }

  return (
    <AuthContext.Provider value={{ user, loading, login, logout }}>
      {children}
    </AuthContext.Provider>
  );
}

const navItems = [
  { to: "/dashboard", label: "Overview", icon: LayoutDashboard },
  { to: "/queue", label: "Print queue", icon: Workflow },
  { to: "/printers", label: "Printers", icon: Printer },
  { to: "/files", label: "Submit a file", icon: FileUp },
  { to: "/history", label: "Job history", icon: FileClock },
  { to: "/scheduling", label: "Scheduler lab", icon: Cpu },
  { to: "/quotas", label: "Quotas", icon: Shield },
  { to: "/analytics", label: "Analytics", icon: BarChart3 },
  { to: "/processes", label: "Processes", icon: Activity, admin: true },
  { to: "/users", label: "Users & access", icon: Users, admin: true },
  { to: "/monitoring", label: "System monitoring", icon: Activity, admin: true },
  { to: "/settings", label: "Settings", icon: Settings },
];

function Protected({ children, admin = false }: { children: ReactNode; admin?: boolean }) {
  const { user, loading } = useAuth();
  const location = useLocation();
  if (loading) return <FullScreenLoading />;
  if (!user) return <Navigate to="/login" replace state={{ from: location.pathname }} />;
  if (admin && user.role !== "admin") return <Navigate to="/dashboard" replace />;
  return <>{children}</>;
}

function FullScreenLoading() {
  return <div className="full-loading"><span className="spinner" /> Loading PrintOS</div>;
}

function App() {
  return (
    <AuthProvider>
      <Routes>
        <Route path="/login" element={<LoginPage />} />
        <Route path="*" element={<Protected><Workspace /></Protected>} />
      </Routes>
    </AuthProvider>
  );
}

function Workspace() {
  const { user, logout } = useAuth();
  const navigate = useNavigate();
  const [mobileOpen, setMobileOpen] = useState(false);
  const [theme, setTheme] = useState(() => localStorage.getItem("printos-theme") ?? "dark");

  useEffect(() => {
    document.body.dataset.theme = theme;
    localStorage.setItem("printos-theme", theme);
  }, [theme]);

  const visibleNav = navItems.filter((item) => !item.admin || user?.role === "admin");
  async function signOut() {
    try { await logout(); }
    finally { navigate("/login", { replace: true }); }
  }
  return (
    <div className="app-shell">
      {mobileOpen && <button className="mobile-backdrop" aria-label="Close navigation" onClick={() => setMobileOpen(false)} />}
      <aside className={`sidebar ${mobileOpen ? "sidebar-open" : ""}`}>
        <div className="brand">
          <div className="brand-mark"><Printer size={19} /></div>
          <div><strong>PrintOS</strong><span>PRINT OPERATIONS</span></div>
          <button className="icon-button mobile-close" onClick={() => setMobileOpen(false)} aria-label="Close navigation"><X size={18} /></button>
        </div>
        <div className="server-chip"><span className="server-dot" /> CUPS-backed adapter</div>
        <nav className="nav-list" aria-label="Main navigation">
          <p className="nav-caption">WORKSPACE</p>
          {visibleNav.slice(0, 8).map((item) => <NavItem key={item.to} {...item} onClick={() => setMobileOpen(false)} />)}
          <p className="nav-caption nav-caption-spaced">ADMINISTRATION</p>
          {visibleNav.slice(8).map((item) => <NavItem key={item.to} {...item} onClick={() => setMobileOpen(false)} />)}
        </nav>
        <div className="sidebar-bottom">
          <div className="profile-card">
            <div className="avatar">{user?.username.slice(0, 1).toUpperCase()}</div>
            <div className="profile-info"><strong>{user?.username}</strong><span>{user?.role} account</span></div>
            <span className="profile-status" title="Signed in"><Check size={13} /></span>
          </div>
          <p className="sidebar-version">PRINTOS WEB · CUPS ADAPTER</p>
        </div>
      </aside>

      <main className="main-area">
        <header className="topbar">
          <button className="icon-button menu-button" onClick={() => setMobileOpen(true)} aria-label="Open navigation"><Menu size={19} /></button>
          <div className="breadcrumb"><span>PrintOS</span><span className="crumb-slash">/</span><strong>{pageTitle()}</strong></div>
          <div className="topbar-actions">
            <div className="connection-indicator"><Shield size={14} /> Authenticated session</div>
            <button className="icon-button theme-toggle" aria-label="Toggle theme" onClick={() => setTheme(theme === "dark" ? "light" : "dark")}>
              {theme === "dark" ? <Sun size={18} /> : <Moon size={18} />}
            </button>
            <button className="icon-button" aria-label="Sign out" title="Sign out" onClick={() => void signOut()}><LogOut size={18} /></button>
          </div>
        </header>
        <div className="page-content">
          <Routes>
            <Route path="/" element={<Navigate to="/dashboard" replace />} />
            <Route path="/dashboard" element={<DashboardPage />} />
            <Route path="/queue" element={<QueuePage />} />
            <Route path="/printers" element={<PrintersPage />} />
            <Route path="/files" element={<FilesPage />} />
            <Route path="/history" element={<HistoryPage />} />
            <Route path="/processes" element={<Protected admin><ProcessesPage /></Protected>} />
            <Route path="/scheduling" element={<SchedulingPage />} />
            <Route path="/users" element={<Protected admin><UsersPage /></Protected>} />
            <Route path="/quotas" element={<QuotasPage />} />
            <Route path="/analytics" element={<AnalyticsPage />} />
            <Route path="/monitoring" element={<Protected admin><MonitoringPage /></Protected>} />
            <Route path="/settings" element={<SettingsPage />} />
            <Route path="*" element={<Navigate to="/dashboard" replace />} />
          </Routes>
        </div>
      </main>
    </div>
  );
}

function NavItem({ to, label, icon: Icon, onClick }: {
  to: string; label: string; icon: typeof Printer; admin?: boolean; onClick: () => void;
}) {
  return (
    <NavLink to={to} onClick={onClick} className={({ isActive }) => `nav-item ${isActive ? "nav-active" : ""}`}>
      <Icon size={17} strokeWidth={1.8} /><span>{label}</span>
    </NavLink>
  );
}

function pageTitle() {
  const path = window.location.pathname;
  return navItems.find((item) => item.to === path)?.label ?? "Overview";
}

function PageHeader({ title, description, action }: { title: string; description: string; action?: ReactNode }) {
  return (
    <div className="page-heading">
      <div><h1>{title}</h1><p>{description}</p></div>
      {action}
    </div>
  );
}

function useResource<T>(path: string) {
  const [data, setData] = useState<T | null>(null);
  const [error, setError] = useState("");
  const [loading, setLoading] = useState(true);
  const [reload, setReload] = useState(0);

  useEffect(() => {
    let active = true;
    setLoading(true);
    api<T>(path)
      .then((result) => { if (active) { setData(result); setError(""); } })
      .catch((reason: Error) => { if (active) setError(reason.message); })
      .finally(() => { if (active) setLoading(false); });
    return () => { active = false; };
  }, [path, reload]);

  return { data, error, loading, refresh: () => setReload((value) => value + 1) };
}

function LoadingPanel({ label = "Loading live data" }: { label?: string }) {
  return <div className="panel-state"><span className="spinner" />{label}</div>;
}

function ErrorPanel({ message, retry }: { message: string; retry?: () => void }) {
  return (
    <div className="error-panel"><AlertCircle size={18} /><div><strong>Unable to load data</strong><p>{message}</p></div>
      {retry && <button className="button button-secondary button-small" onClick={retry}>Retry</button>}
    </div>
  );
}

function EmptyPanel({ title, text }: { title: string; text: string }) {
  return <div className="empty-panel"><div className="empty-icon"><CircleHelp size={20} /></div><strong>{title}</strong><p>{text}</p></div>;
}

function StatusPill({ value }: { value: string }) {
  const kind = /idle|completed|running|accepting|online|^R$|^S$/i.test(value) ? "good"
    : /processing|pending|held|busy|^T|^D/i.test(value) ? "warn" : "bad";
  return <span className={`status-pill status-${kind}`}><span />{value || "unknown"}</span>;
}

function formatBytes(bytes: number) {
  if (!bytes) return "—";
  return bytes < 1024 * 1024 ? `${(bytes / 1024).toFixed(0)} KB` : `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
}

function formatDate(value: string) {
  const date = new Date(value.replace(" ", "T"));
  return Number.isNaN(date.getTime()) ? value : date.toLocaleString([], { dateStyle: "medium", timeStyle: "short" });
}

function StatCard({ label, value, note, icon: Icon, tone = "blue" }: {
  label: string; value: string | number; note: string; icon: typeof Printer; tone?: string;
}) {
  return (
    <article className="stat-card">
      <div className="stat-top"><span>{label}</span><span className={`stat-icon tone-${tone}`}><Icon size={17} /></span></div>
      <strong className="stat-value">{value}</strong><span className="stat-note">{note}</span>
    </article>
  );
}

function DashboardPage() {
  const { data, loading, error, refresh } = useResource<Dashboard>("/dashboard");
  const { user } = useAuth();
  return (
    <>
      <PageHeader title={`Good ${new Date().getHours() < 12 ? "morning" : "day"}, ${user?.username}`}
        description="Live snapshot of your print environment."
        action={<button className="button button-secondary" onClick={refresh}><RefreshCw size={15} /> Refresh</button>} />
      {loading && <LoadingPanel />}
      {error && <ErrorPanel message={error} retry={refresh} />}
      {data && <>
        <section className="stat-grid">
          <StatCard label="Printers" value={data.stats.total_printers} note={`${data.stats.online_printers} online · ${data.stats.offline_printers} offline`} icon={Printer} tone="blue" />
          <StatCard label="Pending jobs" value={data.stats.pending_jobs} note={`${data.stats.running_jobs} currently printing`} icon={Workflow} tone="violet" />
          <StatCard label="Completed jobs" value={data.stats.completed_jobs} note={`${data.stats.failed_jobs} failed or cancelled`} icon={Check} tone="green" />
          <StatCard label={user?.role === "admin" ? "Web accounts" : "Your print role"} value={user?.role === "admin" ? data.stats.active_users : user?.role ?? "Unknown"} note={user?.role === "admin" ? "Active access accounts" : "Linux/CUPS access policy"} icon={Users} tone="amber" />
        </section>
        <div className="dashboard-grid">
          <section className="panel panel-large">
            <div className="panel-heading"><div><h2>Queue activity</h2><p>Current jobs reported by CUPS</p></div><Link className="text-link" to="/queue">Open queue <ArrowDownToLine size={14} /></Link></div>
            {data.jobs.length ? <JobsTable jobs={data.jobs.slice(0, 6)} compact /> : <EmptyPanel title="Queue is clear" text="New print jobs will appear here as CUPS accepts them." />}
          </section>
          <section className="panel">
            <div className="panel-heading"><div><h2>System resources</h2><p>Measured on the CUPS host</p></div><Cpu size={17} className="muted-icon" /></div>
            {data.system.available ? <div className="resource-list">
              <ResourceBar label="CPU usage" value={data.system.cpu_percent} />
              <ResourceBar label="Memory usage" value={data.system.memory_percent} />
              {data.system.memory_used_kb !== null && <span className="resource-detail">{(data.system.memory_used_kb / 1024 / 1024).toFixed(1)} / {((data.system.memory_total_kb ?? 0) / 1024 / 1024).toFixed(1)} GB RAM</span>}
            </div> : <EmptyPanel title="Metrics unavailable" text="Host resource metrics are only available on the Linux print server." />}
            <div className="panel-divider" />
            <h3 className="subheading">Printer status</h3>
            <div className="mini-list">{data.printers.slice(0, 5).map((printer) => <div className="mini-row" key={printer.name}><span>{printer.name}</span><StatusPill value={printer.state} /></div>)}</div>
          </section>
          <section className="panel panel-large">
            <div className="panel-heading"><div><h2>Recent jobs</h2><p>Latest entries from persistent toolkit history</p></div><Link className="text-link" to="/history">View history <ArrowDownToLine size={14} /></Link></div>
            {data.recent_history.length ? <HistoryTable rows={data.recent_history.slice(-6).reverse()} /> : <EmptyPanel title="No history yet" text="Print jobs submitted through the toolkit will be recorded here." />}
          </section>
          <section className="panel">
            <div className="panel-heading"><div><h2>Quota overview</h2><p>Existing script-level page quotas</p></div><Link className="text-link" to="/quotas">Details</Link></div>
            {data.quotas.length ? data.quotas.slice(0, 5).map((quota) => <QuotaMeter key={quota.username} quota={quota} />) : <EmptyPanel title="No quota records" text="Quota usage appears after accounts submit jobs." />}
          </section>
          {user?.role === "admin" && <section className="panel panel-large">
            <div className="panel-heading"><div><h2>Recent activity</h2><p>Audit events from the existing suite audit log</p></div><Link className="text-link" to="/monitoring">Monitoring</Link></div>
            {data.recent_activity.length ? <div className="activity-list">{data.recent_activity.slice(-6).reverse().map((event, index) => <div className="activity-row" key={`${event.timestamp}-${event.action}-${index}`}><span className="activity-icon"><Activity size={14} /></span><div><strong>{event.action}</strong><span>{event.username} · {event.module}</span></div><time>{formatDate(event.timestamp)}</time></div>)}</div> : <EmptyPanel title="No recent audit events" text="Existing toolkit actions will be listed here." />}
          </section>}
        </div>
      </>}
    </>
  );
}

function ResourceBar({ label, value }: { label: string; value: number | null }) {
  const actual = value ?? 0;
  return <div className="resource-item"><div><span>{label}</span><strong>{value === null ? "—" : `${value}%`}</strong></div><div className="meter-track"><span style={{ width: `${Math.min(100, actual)}%` }} /></div></div>;
}

function JobsTable({ jobs, compact = false, onCancel, onAction, destinations, isAdmin = false }: {
  jobs: PrintJob[];
  compact?: boolean;
  onCancel?: (id: string) => void;
  onAction?: (id: string, action: string, value?: string) => void;
  destinations?: PrinterType[];
  isAdmin?: boolean;
}) {
  return (
    <div className="table-scroll"><table><thead><tr><th>Job ID</th><th>Owner</th><th>Document / queue</th><th>Size</th><th>Status</th>{!compact && <th>Priority</th>}{(onCancel || onAction) && <th>Actions</th>}</tr></thead>
      <tbody>{jobs.map((job) => <tr key={job.id}><td className="mono">#{job.id}</td><td>{job.username}</td><td><strong>{job.printer}</strong><span className="cell-sub">{job.message || "CUPS job"}</span></td><td>{formatBytes(job.file_size)}</td><td><StatusPill value={job.status} /></td>{!compact && <td>{job.priority ?? "—"}</td>}{(onCancel || onAction) && <td><div className="job-actions">
        {onAction && job.status === "held" && <button className="button button-secondary button-small" onClick={() => onAction(job.id, "release")}>Release</button>}
        {onAction && job.status !== "held" && job.status !== "processing" && <button className="button button-secondary button-small" onClick={() => onAction(job.id, "hold")}>Hold</button>}
        {onAction && <select aria-label={`Set priority for job ${job.id}`} defaultValue="" onChange={(event) => { if (event.target.value) onAction(job.id, "priority", event.target.value); event.target.value = ""; }}><option value="" disabled>Priority</option><option value="25">25</option><option value="50">50</option><option value="75">75</option><option value="100">100</option></select>}
        {onAction && isAdmin && <select aria-label={`Move job ${job.id}`} defaultValue="" onChange={(event) => { if (event.target.value) onAction(job.id, "move", event.target.value); event.target.value = ""; }}><option value="" disabled>Move to…</option>{(destinations ?? []).filter((entry) => entry.name !== job.printer).map((entry) => <option key={entry.name} value={entry.name}>{entry.name}</option>)}</select>}
        {onCancel && <button className="button button-danger button-small" onClick={() => onCancel(job.id)}>Cancel</button>}
      </div></td>}</tr>)}</tbody>
    </table></div>
  );
}

function HistoryTable({ rows }: { rows: HistoryJob[] }) {
  return (
    <div className="table-scroll"><table><thead><tr><th>Job</th><th>Submitted</th><th>User</th><th>Printer</th><th>Document</th><th>Pages</th><th>Status</th></tr></thead>
      <tbody>{rows.map((row) => <tr key={`${row.id}-${row.submitted_at}`}><td className="mono">#{row.id}</td><td>{formatDate(row.submitted_at)}</td><td>{row.username}</td><td>{row.printer}</td><td>{row.title}</td><td>{row.pages * row.copies}</td><td><StatusPill value={row.status} /></td></tr>)}</tbody>
    </table></div>
  );
}

function QueuePage() {
  const { data, loading, error, refresh } = useResource<PrintJob[]>("/jobs");
  const { data: printers } = useResource<PrinterType[]>("/printers");
  const { user } = useAuth();
  const [search, setSearch] = useState("");
  const [actionError, setActionError] = useState("");
  const filtered = useMemo(() => (data ?? []).filter((job) =>
    `${job.id} ${job.username} ${job.printer} ${job.status} ${job.message}`.toLowerCase().includes(search.toLowerCase())
  ), [data, search]);
  async function cancel(id: string) {
    setActionError("");
    try { await api(`/jobs/${encodeURIComponent(id)}/cancel`, { method: "POST" }); refresh(); }
    catch (reason) { setActionError((reason as Error).message); }
  }
  async function action(id: string, type: string, value?: string) {
    setActionError("");
    try {
      const body = type === "priority" ? JSON.stringify({ priority: Number(value) })
        : type === "move" ? JSON.stringify({ printer: value }) : undefined;
      await api(`/jobs/${encodeURIComponent(id)}/${type}`, {
        method: "POST",
        ...(body ? { body } : {}),
      });
      refresh();
    } catch (reason) { setActionError((reason as Error).message); }
  }
  return (
    <>
      <PageHeader title="Smart print queue" description="Live, non-completed print jobs from the CUPS scheduler."
        action={<button className="button button-secondary" onClick={refresh}><RefreshCw size={15} /> Refresh</button>} />
      <section className="panel">
        <div className="toolbar"><div className="search-field"><Search size={16} /><input value={search} onChange={(event) => setSearch(event.target.value)} placeholder="Search jobs, users, printers..." /></div><span className="result-count">{filtered.length} jobs</span></div>
        {actionError && <p className="inline-error">{actionError}</p>}
        {loading && <LoadingPanel />}
        {error && <ErrorPanel message={error} retry={refresh} />}
        {data && (filtered.length ? <JobsTable jobs={filtered} onCancel={(id) => void cancel(id)} onAction={(id, type, value) => void action(id, type, value)} destinations={printers ?? []} isAdmin={user?.role === "admin"} /> : <EmptyPanel title={search ? "No matching jobs" : "Queue is clear"} text={search ? "Try a different search term." : "There are no active jobs in CUPS right now."} />)}
      </section>
    </>
  );
}

function PrintersPage() {
  const { data, loading, error, refresh } = useResource<PrinterType[]>("/printers");
  const { user } = useAuth();
  const [actionError, setActionError] = useState("");
  async function control(printer: string, action: "pause" | "resume") {
    setActionError("");
    try { await api(`/printers/${encodeURIComponent(printer)}/${action}`, { method: "POST" }); refresh(); }
    catch (reason) { setActionError((reason as Error).message); }
  }
  return (
    <>
      <PageHeader title="Printer management" description="Destinations and printer classes reported by CUPS."
        action={<button className="button button-secondary" onClick={refresh}><RefreshCw size={15} /> Refresh</button>} />
      {actionError && <p className="inline-error">{actionError}</p>}
      <div className="printer-grid">
        {loading && <LoadingPanel />}
        {error && <ErrorPanel message={error} retry={refresh} />}
        {data?.map((printer) => <article className="printer-card" key={printer.name}>
          <div className="printer-card-top"><div className="printer-card-icon"><Printer size={19} /></div><StatusPill value={printer.state} /></div>
          <h2>{printer.name}</h2><p>{printer.is_class ? "Printer class" : "CUPS destination"}</p>
          <div className="printer-details"><div><span>Accepting jobs</span><strong>{printer.accepting_jobs ? "Yes" : "No"}</strong></div><div><span>Queued jobs</span><strong>{printer.queue_length}</strong></div></div>
          {printer.message && <div className="printer-message">{printer.message}</div>}
          <div className="printer-actions">{user?.role === "admin" && (printer.state === "disabled" ? <button className="button button-secondary button-small" onClick={() => void control(printer.name, "resume")}>Resume printer</button> : <button className="button button-secondary button-small" onClick={() => void control(printer.name, "pause")}>Pause printer</button>)}<span className="readonly-note"><Shield size={14} /> Creation and configuration stay on the CUPS host</span></div>
        </article>)}
      </div>
      {data && data.length === 0 && <EmptyPanel title="No CUPS destinations found" text="Configure printers on the Linux print server using the existing setup tools." />}
    </>
  );
}

function FilesPage() {
  const [file, setFile] = useState<File | null>(null);
  const [printer, setPrinter] = useState("");
  const [priority, setPriority] = useState(50);
  const [copies, setCopies] = useState(1);
  const [title, setTitle] = useState("");
  const [notice, setNotice] = useState("");
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const printers = useResource<PrinterType[]>("/printers");
  useEffect(() => {
    if (!printer && printers.data?.length) setPrinter(printers.data.find((entry) => !entry.is_class)?.name ?? printers.data[0].name);
  }, [printer, printers.data]);
  async function submit(event: FormEvent) {
    event.preventDefault();
    if (!file) { setError("Choose a file to submit."); return; }
    setBusy(true); setError(""); setNotice("");
    const body = new FormData();
    body.append("upload", file);
    body.append("printer", printer);
    body.append("copies", String(copies));
    body.append("priority", String(priority));
    if (title.trim()) body.append("title", title.trim());
    try {
      const result = await api<{ id: string }>("/jobs", { method: "POST", body });
      setNotice(`Job #${result.id} was accepted by CUPS and recorded by the existing toolkit.`);
      setFile(null);
      (document.getElementById("upload-input") as HTMLInputElement | null)?.value && ((document.getElementById("upload-input") as HTMLInputElement).value = "");
    } catch (reason) { setError((reason as Error).message); }
    finally { setBusy(false); }
  }
  return (
    <>
      <PageHeader title="File management" description="Validate and submit a document through the existing toolkit and CUPS." />
      <div className="form-layout">
        <form className="panel form-panel" onSubmit={(event) => void submit(event)}>
          <div className="panel-heading"><div><h2>New print job</h2><p>Existing file-size, type, role and quota rules are enforced.</p></div><FileUp size={18} className="muted-icon" /></div>
          {error && <p className="inline-error">{error}</p>}{notice && <p className="inline-success">{notice}</p>}
          <label className="field-label">Document
            <input id="upload-input" type="file" required onChange={(event) => setFile(event.target.files?.[0] ?? null)} />
            <span className="field-help">The backend checks MIME type and configured maximum size.</span>
          </label>
          <label className="field-label">Printer / class
            <select required value={printer} onChange={(event) => setPrinter(event.target.value)}>
              {(printers.data ?? []).map((entry) => <option key={entry.name} value={entry.name}>{entry.name}{entry.is_class ? " · class" : ""}</option>)}
            </select>
          </label>
          <div className="field-row">
            <label className="field-label">Copies<input type="number" min="1" max="99" value={copies} onChange={(event) => setCopies(Number(event.target.value))} /></label>
            <label className="field-label">Priority<input type="number" min="1" max="100" value={priority} onChange={(event) => setPriority(Number(event.target.value))} /></label>
          </div>
          <label className="field-label">Job title (optional)<input maxLength={128} value={title} onChange={(event) => setTitle(event.target.value)} placeholder={file?.name ?? "Use file name"} /></label>
          <button className="button button-primary" disabled={busy || printers.loading || !printer}>{busy ? <><span className="spinner spinner-small" /> Submitting…</> : <><FileUp size={16} /> Submit to CUPS</>}</button>
        </form>
        <aside className="panel info-panel"><div className="info-icon"><Shield size={18} /></div><h2>Protected submission</h2><p>PrintOS sends this document to the current CUPS server. The server-side module validates it, checks the mapped Linux user's role and quota, then records it in persistent toolkit history.</p><div className="info-list"><span><Check size={14} /> File validation</span><span><Check size={14} /> Existing role and quota checks</span><span><Check size={14} /> CUPS job ID and history</span></div>{printers.error && <p className="inline-error">{printers.error}</p>}</aside>
      </div>
    </>
  );
}

function HistoryPage() {
  const [status, setStatus] = useState("");
  const path = `/history?limit=250${status ? `&status_filter=${encodeURIComponent(status)}` : ""}`;
  const { data, loading, error, refresh } = useResource<HistoryJob[]>(path);
  return (
    <>
      <PageHeader title="Job history" description="Persistent print records from the existing toolkit history store."
        action={<button className="button button-secondary" onClick={refresh}><RefreshCw size={15} /> Sync & refresh</button>} />
      <section className="panel"><div className="toolbar"><label className="filter-field">Status<select value={status} onChange={(event) => setStatus(event.target.value)}><option value="">All statuses</option><option>completed</option><option>processing</option><option>failed</option><option>canceled</option><option>held</option></select></label><span className="result-count">{data?.length ?? 0} records</span></div>
        {loading && <LoadingPanel />}{error && <ErrorPanel message={error} retry={refresh} />}
        {data && (data.length ? <HistoryTable rows={[...data].reverse()} /> : <EmptyPanel title="No matching history" text="History is read from the suite's job_history.db and synchronized with CUPS." />)}
      </section>
    </>
  );
}

function ProcessesPage() {
  const { data, loading, error, refresh } = useResource<ProcessInfo[]>("/processes");
  const [actionError, setActionError] = useState("");
  async function processAction(pid: number, action: "stop" | "resume" | "terminate") {
    if (action === "terminate" && !window.confirm(`Terminate CUPS process ${pid}? The active job may fail.`)) return;
    setActionError("");
    try { await api(`/processes/${pid}/action`, { method: "POST", body: JSON.stringify({ action }) }); refresh(); }
    catch (reason) { setActionError((reason as Error).message); }
  }
  return (
    <>
      <PageHeader title="Process management" description="Live cupsd descendants and job mappings from the Linux process manager."
        action={<button className="button button-secondary" onClick={refresh}><RefreshCw size={15} /> Refresh</button>} />
      <section className="notice-banner"><Shield size={17} /><span>Signal actions are administrator-only and restricted by the existing process manager to CUPS descendants.</span></section>
      <section className="panel">
        {actionError && <p className="inline-error">{actionError}</p>}
        {loading && <LoadingPanel />}{error && <ErrorPanel message={error} retry={refresh} />}
        {data && (data.length ? <div className="table-scroll"><table><thead><tr><th>PID</th><th>Parent</th><th>Role</th><th>Job</th><th>CPU</th><th>Memory</th><th>State</th><th>Command</th><th>Actions</th></tr></thead><tbody>
          {data.map((process) => <tr key={process.pid}><td className="mono">{process.pid}</td><td className="mono">{process.ppid}</td><td>{process.role}</td><td>{process.job_id}</td><td>{process.cpu_percent}%</td><td>{process.memory_percent}%</td><td><StatusPill value={process.state} /></td><td className="command-cell">{process.command}</td><td className="job-actions">{process.state.startsWith("T") ? <button className="button button-secondary button-small" onClick={() => void processAction(process.pid, "resume")}>Resume</button> : <button className="button button-secondary button-small" onClick={() => void processAction(process.pid, "stop")}>Stop</button>}<button className="button button-danger button-small" onClick={() => void processAction(process.pid, "terminate")}>Terminate</button></td></tr>)}
        </tbody></table></div> : <EmptyPanel title="No CUPS child processes" text="Process information appears while CUPS workers are active." />)}
      </section>
    </>
  );
}

function SchedulingPage() {
  const [algorithm, setAlgorithm] = useState("fcfs");
  const [quantum, setQuantum] = useState(2);
  const [processes, setProcesses] = useState([{ arrival_time: 0, burst_time: 5, priority: 50 }]);
  const [result, setResult] = useState<ScheduleResult | null>(null);
  const [comparison, setComparison] = useState<ScheduleResult[] | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const history = useResource<Array<{
    id: number;
    algorithm: string;
    time_quantum: number;
    average_waiting_time: number;
    average_turnaround_time: number;
    average_response_time: number;
    created_at: string;
  }>>("/scheduling/history?limit=8");

  function updateProcess(index: number, field: keyof typeof processes[number], value: number) {
    setProcesses((current) => current.map((process, row) => row === index ? { ...process, [field]: value } : process));
  }
  async function run(compare = false) {
    setBusy(true); setError(""); setResult(null); setComparison(null);
    try {
      if (compare) {
        const response = await api<{ results: ScheduleResult[] }>("/scheduling/compare", {
          method: "POST", body: JSON.stringify({ time_quantum: quantum, processes }),
        });
        setComparison(response.results);
      } else {
        setResult(await api<ScheduleResult>("/scheduling/run", {
          method: "POST", body: JSON.stringify({ algorithm, time_quantum: quantum, processes }),
        }));
      }
      history.refresh();
    } catch (reason) { setError((reason as Error).message); }
    finally { setBusy(false); }
  }
  return (
    <>
      <PageHeader title="CPU scheduling simulator" description="Runs the existing Bash scheduler algorithms; the browser only visualizes returned results." />
      <div className="scheduling-layout">
        <section className="panel scheduler-form">
          <div className="panel-heading"><div><h2>Workload</h2><p>Up to 15 processes · burst is measured in pages/time units</p></div><Cpu size={17} className="muted-icon" /></div>
          <div className="field-row"><label className="field-label">Algorithm<select value={algorithm} onChange={(event) => setAlgorithm(event.target.value)}><option value="fcfs">FCFS</option><option value="sjf">SJF · non-preemptive</option><option value="srtf">SRTF · preemptive</option><option value="prio">Priority · non-preemptive</option><option value="rr">Round Robin</option></select></label>
            {algorithm === "rr" && <label className="field-label">Time quantum<input type="number" min="1" max="100000" value={quantum} onChange={(event) => setQuantum(Number(event.target.value))} /></label>}</div>
          <div className="process-editor">
            <div className="process-editor-head"><span>Process</span><span>Arrival</span><span>Burst</span><span>Priority</span><span /></div>
            {processes.map((process, index) => <div className="process-editor-row" key={index}><strong>P{index + 1}</strong>
              <input aria-label={`P${index + 1} arrival`} type="number" min="0" value={process.arrival_time} onChange={(event) => updateProcess(index, "arrival_time", Number(event.target.value))} />
              <input aria-label={`P${index + 1} burst`} type="number" min="1" value={process.burst_time} onChange={(event) => updateProcess(index, "burst_time", Number(event.target.value))} />
              <input aria-label={`P${index + 1} priority`} type="number" min="1" max="100" value={process.priority} onChange={(event) => updateProcess(index, "priority", Number(event.target.value))} />
              <button className="icon-button row-remove" disabled={processes.length === 1} onClick={() => setProcesses((current) => current.filter((_, row) => row !== index))} aria-label={`Remove P${index + 1}`}><X size={15} /></button>
            </div>)}
          </div>
          <button className="button button-secondary add-process" disabled={processes.length >= 15} onClick={() => setProcesses((current) => [...current, { arrival_time: 0, burst_time: 3, priority: 50 }])}>+ Add process</button>
          {error && <p className="inline-error">{error}</p>}
          <div className="button-row"><button className="button button-primary" disabled={busy} onClick={() => void run()}>{busy ? "Running…" : "Run simulation"}</button><button className="button button-secondary" disabled={busy} onClick={() => void run(true)}>{busy ? "Comparing…" : "Compare algorithms"}</button></div>
        </section>
        <section className="panel result-panel">
          <div className="panel-heading"><div><h2>Simulation result</h2><p>Calculated by the existing backend scheduler</p></div><Workflow size={17} className="muted-icon" /></div>
          {busy && <LoadingPanel label="Calculating with backend algorithms" />}
          {!busy && !result && !comparison && <EmptyPanel title="Ready to simulate" text="Configure the workload and run a backend calculation. No results are generated in the browser." />}
          {result && <ScheduleOutput result={result} />}
          {comparison && <div className="comparison-list">{comparison.map((row) => <div className="comparison-row" key={row.algorithm}><strong>{row.algorithm.toUpperCase()}</strong><span>Avg. wait <b>{row.average_waiting_time}</b></span><span>Avg. turnaround <b>{row.average_turnaround_time}</b></span><span>Avg. response <b>{row.average_response_time}</b></span></div>)}</div>}
          <div className="panel-divider" />
          <div className="panel-heading"><div><h2>Recent simulations</h2><p>Saved API runs from the SQL scheduling history</p></div><button className="icon-button" onClick={history.refresh} aria-label="Refresh simulation history"><RefreshCw size={15} /></button></div>
          {history.loading && <LoadingPanel label="Loading saved simulations" />}
          {history.error && <p className="inline-error">{history.error}</p>}
          {history.data?.map((run) => <div className="comparison-row" key={run.id}><strong>{run.algorithm.toUpperCase()}</strong><span>Wait <b>{run.average_waiting_time}</b></span><span>Turnaround <b>{run.average_turnaround_time}</b></span><span>{formatDate(run.created_at)}</span></div>)}
        </section>
      </div>
    </>
  );
}

function ScheduleOutput({ result }: { result: ScheduleResult }) {
  return (
    <div className="schedule-output">
      <div className="metric-strip"><div><span>Avg. waiting</span><strong>{result.average_waiting_time}</strong></div><div><span>Avg. turnaround</span><strong>{result.average_turnaround_time}</strong></div><div><span>Avg. response</span><strong>{result.average_response_time}</strong></div><div><span>Context switches</span><strong>{result.context_switches}</strong></div></div>
      <h3 className="subheading gantt-title">Gantt chart <span>time units</span></h3>
      <div className="gantt-wrap"><div className="gantt-bar">{result.gantt.map((segment, index) => <div title={`${segment.process}: ${segment.start} to ${segment.end} (${segment.end - segment.start} time units)`} className={`gantt-segment gantt-${index % 6} ${segment.process === "idle" ? "gantt-idle" : ""}`} key={`${segment.process}-${segment.start}-${index}`} style={{ flex: Math.max(1, segment.end - segment.start) }}><strong>{segment.process}</strong><span>{segment.start}–{segment.end}</span></div>)}</div></div>
      <div className="table-scroll"><table><thead><tr><th>Process</th><th>Arrival</th><th>Burst</th><th>Priority</th><th>Completion</th><th>TAT</th><th>Waiting</th><th>Response</th></tr></thead><tbody>{result.processes.map((process) => <tr key={process.name}><td>{process.name}</td><td>{process.arrival_time}</td><td>{process.burst_time}</td><td>{process.priority}</td><td>{process.completion_time}</td><td>{process.turnaround_time}</td><td>{process.waiting_time}</td><td>{process.response_time}</td></tr>)}</tbody></table></div>
    </div>
  );
}

function UsersPage() {
  const { data, loading, error, refresh } = useResource<User[]>("/users");
  const [username, setUsername] = useState("");
  const [password, setPassword] = useState("");
  const [role, setRole] = useState("staff");
  const [message, setMessage] = useState("");
  const [formError, setFormError] = useState("");
  async function create(event: FormEvent) {
    event.preventDefault(); setMessage(""); setFormError("");
    try {
      await api("/users", { method: "POST", body: JSON.stringify({ username, password, role }) });
      setMessage(`Web access provisioned for Linux account ${username}.`);
      setUsername(""); setPassword(""); refresh();
    } catch (reason) { setFormError((reason as Error).message); }
  }
  async function changeRole(user: User, value: string) {
    try {
      await api(`/users/${user.id}/role`, { method: "PATCH", body: JSON.stringify({ role: value }) });
      refresh();
    } catch (reason) { setFormError((reason as Error).message); }
  }
  return (
    <>
      <PageHeader title="Users & access" description="Provision web credentials for existing Linux users; role changes are applied through the current access-control module." />
      <div className="form-layout">
        <form className="panel form-panel" onSubmit={(event) => void create(event)}><div className="panel-heading"><div><h2>Register an existing account</h2><p>The Linux account must already exist on this host.</p></div><Users size={18} className="muted-icon" /></div>
          {formError && <p className="inline-error">{formError}</p>}{message && <p className="inline-success">{message}</p>}
          <label className="field-label">Linux username<input required pattern="[A-Za-z_][A-Za-z0-9_.-]{0,63}" value={username} onChange={(event) => setUsername(event.target.value)} /></label>
          <label className="field-label">Web password<input required type="password" minLength={12} value={password} onChange={(event) => setPassword(event.target.value)} autoComplete="new-password" /><span className="field-help">At least 12 characters. Stored with scrypt password hashing.</span></label>
          <label className="field-label">Print role<select value={role} onChange={(event) => setRole(event.target.value)}><option value="guest">Guest</option><option value="staff">Staff</option><option value="admin">Administrator</option></select></label>
          <button className="button button-primary">Provision web access</button>
        </form>
        <section className="panel user-list-panel"><div className="panel-heading"><div><h2>Web accounts</h2><p>{data?.length ?? 0} provisioned identities</p></div><button className="icon-button" onClick={refresh} aria-label="Refresh users"><RefreshCw size={16} /></button></div>
          {loading && <LoadingPanel />}{error && <ErrorPanel message={error} retry={refresh} />}
          {data?.map((account) => <div className="user-row" key={account.id}><div className="avatar">{account.username.slice(0, 1).toUpperCase()}</div><div className="user-row-main"><strong>{account.username}</strong><span>Linux: {account.posix_username} · {account.active ? "Active" : "Blocked"}</span></div><select aria-label={`Role for ${account.username}`} value={account.active ? account.role : "blocked"} onChange={(event) => void changeRole(account, event.target.value)}><option value="admin">Admin</option><option value="staff">Staff</option><option value="guest">Guest</option><option value="blocked">Blocked</option></select></div>)}
        </section>
      </div>
    </>
  );
}

function QuotaMeter({ quota }: { quota: Quota }) {
  const unlimited = quota.limit_pages === 0;
  const percent = unlimited ? 0 : Math.min(100, quota.used_pages / quota.limit_pages * 100);
  return <div className="quota-meter"><div className="quota-meter-head"><span>{quota.username} <small>{quota.role}</small></span><span>{quota.used_pages} / {unlimited ? "∞" : quota.limit_pages} pages</span></div><div className="meter-track"><span className={percent >= 90 ? "meter-danger" : ""} style={{ width: unlimited ? "0%" : `${percent}%` }} /></div></div>;
}

function QuotasPage() {
  const { data, loading, error, refresh } = useResource<Quota[]>("/quotas");
  const { user } = useAuth();
  const [actionError, setActionError] = useState("");
  async function reset(username: string) {
    if (!window.confirm(`Reset the page quota for ${username}?`)) return;
    setActionError("");
    try { await api(`/quotas/${encodeURIComponent(username)}/reset`, { method: "POST" }); refresh(); }
    catch (reason) { setActionError((reason as Error).message); }
  }
  return (
    <>
      <PageHeader title="User quotas" description="Live usage and limits from the existing script-level quota store."
        action={<button className="button button-secondary" onClick={refresh}><RefreshCw size={15} /> Refresh</button>} />
      <section className="panel">
        {actionError && <p className="inline-error">{actionError}</p>}
        {loading && <LoadingPanel />}{error && <ErrorPanel message={error} retry={refresh} />}
        {data && (data.length ? <div className="quota-grid">{data.map((quota) => <article className="quota-card" key={quota.username}><div className="quota-card-title"><div className="avatar avatar-small">{quota.username.slice(0, 1).toUpperCase()}</div><div><strong>{quota.username}</strong><span>{quota.role}</span></div>{user?.role === "admin" && <button className="button button-secondary button-small" onClick={() => void reset(quota.username)}>Reset</button>}</div><QuotaMeter quota={quota} /><p>{quota.limit_pages === 0 ? "No configured page limit" : `${Math.max(0, quota.limit_pages - quota.used_pages)} pages remaining in current period`}</p></article>)}</div> : <EmptyPanel title="No quota records" text="The backend creates quota records when print jobs are submitted." />)}
      </section>
    </>
  );
}

type Analytics = { total_jobs: number; printed_pages: number; by_printer: Array<{ name: string; jobs: number }>; by_status: Array<{ name: string; jobs: number }>; by_day: Array<{ date: string; jobs: number }> };
const chartColors = ["#6d8bff", "#a580ff", "#44c6a5", "#ffb454", "#ff7189"];

function AnalyticsPage() {
  const { data, loading, error, refresh } = useResource<Analytics>("/analytics");
  return (
    <>
      <PageHeader title="Analytics & reports" description="Aggregations derived from persistent toolkit job history."
        action={<button className="button button-secondary" onClick={refresh}><RefreshCw size={15} /> Refresh</button>} />
      {loading && <LoadingPanel />}{error && <ErrorPanel message={error} retry={refresh} />}
      {data && <>
        <section className="stat-grid stat-grid-two"><StatCard label="Recorded jobs" value={data.total_jobs} note="From job_history.db" icon={FileClock} /><StatCard label="Pages submitted" value={data.printed_pages.toLocaleString()} note="Pages × copies across history" icon={FileUp} tone="green" /></section>
        <div className="chart-grid">
          <section className="panel chart-panel"><div className="panel-heading"><div><h2>Jobs by printer</h2><p>Historical submissions by destination</p></div></div>
            {data.by_printer.length ? <div className="chart-area"><ResponsiveContainer width="100%" height="100%"><BarChart data={data.by_printer} margin={{ top: 10, right: 12, bottom: 0, left: -18 }}><CartesianGrid strokeDasharray="3 3" vertical={false} /><XAxis dataKey="name" tickLine={false} axisLine={false} /><YAxis allowDecimals={false} tickLine={false} axisLine={false} /><Tooltip /><Bar dataKey="jobs" fill="#758cff" radius={[5, 5, 0, 0]} /></BarChart></ResponsiveContainer></div> : <EmptyPanel title="No printer data" text="History will be charted once jobs have been recorded." />}</section>
          <section className="panel chart-panel"><div className="panel-heading"><div><h2>Job status</h2><p>Recorded status distribution</p></div></div>
            {data.by_status.length ? <div className="chart-area"><ResponsiveContainer width="100%" height="100%"><PieChart><Pie data={data.by_status} dataKey="jobs" nameKey="name" innerRadius={62} outerRadius={95} paddingAngle={4}>{data.by_status.map((entry, index) => <Cell key={entry.name} fill={chartColors[index % chartColors.length]} />)}</Pie><Tooltip /></PieChart></ResponsiveContainer></div> : <EmptyPanel title="No status data" text="Status totals will appear after jobs are recorded." />}</section>
          <section className="panel chart-panel chart-wide"><div className="panel-heading"><div><h2>Recent job volume</h2><p>Daily jobs in the last 30 recorded dates</p></div></div>
            {data.by_day.length ? <div className="chart-area"><ResponsiveContainer width="100%" height="100%"><LineChart data={data.by_day} margin={{ top: 10, right: 12, bottom: 0, left: -18 }}><CartesianGrid strokeDasharray="3 3" vertical={false} /><XAxis dataKey="date" tickLine={false} axisLine={false} /><YAxis allowDecimals={false} tickLine={false} axisLine={false} /><Tooltip /><Line type="monotone" dataKey="jobs" stroke="#44c6a5" strokeWidth={2.5} dot={false} /></LineChart></ResponsiveContainer></div> : <EmptyPanel title="No timeline data" text="Daily print volume will appear when jobs exist in history." />}</section>
        </div>
      </>}
    </>
  );
}

function MonitoringPage() {
  const { data, loading, error, refresh } = useResource<{ cups_available: boolean; printer_count: number; system: Dashboard["system"]; api_time: string }>("/system/health");
  return (
    <>
      <PageHeader title="System monitoring" description="Health and host metrics from the Linux CUPS server."
        action={<button className="button button-secondary" onClick={refresh}><RefreshCw size={15} /> Refresh</button>} />
      {loading && <LoadingPanel />}{error && <ErrorPanel message={error} retry={refresh} />}
      {data && <><section className="stat-grid stat-grid-three"><StatCard label="CUPS scheduler" value={data.cups_available ? "Available" : "Unavailable"} note="Verified through the bridge" icon={Printer} tone="green" /><StatCard label="Destinations" value={data.printer_count} note="Printers and classes" icon={Workflow} tone="violet" /><StatCard label="Last checked" value={formatDate(data.api_time)} note="API health sample" icon={Clock3} tone="amber" /></section>
        <section className="panel monitor-panel"><div className="panel-heading"><div><h2>Host resources</h2><p>Measured from Linux /proc</p></div><Activity size={17} className="muted-icon" /></div>
          {data.system.available ? <div className="resource-grid"><ResourceBar label="CPU utilization" value={data.system.cpu_percent} /><ResourceBar label="Memory utilization" value={data.system.memory_percent} /></div> : <EmptyPanel title="Metrics unavailable" text="Resource sampling requires Linux /proc and cannot be synthesized on this host." />}
        </section></>}
    </>
  );
}

function SettingsPage() {
  const { user } = useAuth();
  return (
    <>
      <PageHeader title="Settings" description="Application and account information. Host CUPS configuration remains managed by the existing server tools." />
      <div className="settings-grid"><section className="panel settings-section"><div className="panel-heading"><div><h2>Signed-in account</h2><p>Your web identity and linked operating-system user</p></div><Shield size={18} className="muted-icon" /></div>
        <div className="setting-row"><span>Web username</span><strong>{user?.username}</strong></div><div className="setting-row"><span>Linux account</span><strong>{user?.posix_username}</strong></div><div className="setting-row"><span>Print role</span><StatusPill value={user?.role ?? "unknown"} /></div><div className="setting-row"><span>Access status</span><StatusPill value={user?.active ? "active" : "blocked"} /></div>
      </section><section className="panel settings-section"><div className="panel-heading"><div><h2>Operational boundary</h2><p>PrintOS web integration</p></div><Settings size={18} className="muted-icon" /></div><div className="setting-row"><span>Print scheduler</span><strong>CUPS</strong></div><div className="setting-row"><span>Queue/history source</span><strong>Existing CUPS + toolkit stores</strong></div><div className="setting-row"><span>Supported simulator</span><strong>FCFS · SJF · SRTF · Priority · RR</strong></div><div className="setting-row"><span>Printer configuration</span><strong>Server-side administration only</strong></div><p className="setting-help">Database settings and service credentials are intentionally never exposed in the browser.</p></section></div>
    </>
  );
}

function LoginPage() {
  const { user, loading, login } = useAuth();
  const navigate = useNavigate();
  const location = useLocation();
  const [username, setUsername] = useState("");
  const [password, setPassword] = useState("");
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const from = (location.state as { from?: string } | null)?.from ?? "/dashboard";
  if (loading) return <FullScreenLoading />;
  if (user) return <Navigate to="/dashboard" replace />;

  async function submit() {
    setBusy(true); setError("");
    try { await login(username, password); navigate(from, { replace: true }); }
    catch (reason) { setError((reason as Error).message); }
    finally { setBusy(false); }
  }
  return (
    <div className="login-page"><div className="login-decoration decoration-one" /><div className="login-decoration decoration-two" />
      <div className="login-brand"><div className="brand-mark"><Printer size={20} /></div><div><strong>PrintOS</strong><span>PRINT OPERATIONS</span></div></div>
      <div className="login-content"><div className="login-eyebrow"><span className="online-dot" /> SECURE SERVER ACCESS</div><h1>Print operations,<br /><span>in focus.</span></h1><p className="login-copy">A clear view of your queues, printers, and system workload.</p>
        <form className="login-card" onSubmit={(event) => { event.preventDefault(); void submit(); }}><div><h2>Welcome back</h2><p>Sign in with your provisioned PrintOS account.</p></div>
          {error && <p className="inline-error">{error}</p>}
          <label className="field-label">Username<input autoComplete="username" required value={username} onChange={(event) => setUsername(event.target.value)} /></label>
          <label className="field-label">Password<input type="password" autoComplete="current-password" required value={password} onChange={(event) => setPassword(event.target.value)} /></label>
          <button className="button button-primary login-submit" disabled={busy}>{busy ? "Signing in…" : "Sign in"} <ArrowDownToLine size={16} /></button>
          <p className="login-note">Access is provisioned by a PrintOS administrator for an existing Linux account.</p>
        </form><div className="login-footer">CUPS-backed · Role-protected · Live data</div>
      </div>
    </div>
  );
}

export default App;
