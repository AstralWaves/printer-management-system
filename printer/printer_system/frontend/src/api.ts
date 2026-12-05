export type User = {
  id: number;
  username: string;
  posix_username: string;
  email: string | null;
  role: "admin" | "staff" | "guest";
  active: boolean;
  created_at: string;
};

export type Printer = {
  name: string;
  state: string;
  accepting_jobs: boolean;
  queue_length: number;
  message: string;
  is_class: boolean;
};

export type PrintJob = {
  id: string;
  printer: string;
  username: string;
  file_size: number;
  status: string;
  priority: number | null;
  message: string;
};

export type HistoryJob = {
  id: string;
  submitted_at: string;
  username: string;
  printer: string;
  title: string;
  pages: number;
  copies: number;
  status: string;
  priority: number;
};

export type Dashboard = {
  stats: Record<string, number>;
  printers: Printer[];
  jobs: PrintJob[];
  recent_history: HistoryJob[];
  recent_activity: Array<Record<string, string>>;
  quotas: Quota[];
  system: {
    available: boolean;
    cpu_percent: number | null;
    memory_percent: number | null;
    memory_used_kb: number | null;
    memory_total_kb: number | null;
  };
};

export type Quota = {
  username: string;
  role: string;
  used_pages: number;
  limit_pages: number;
};

export type ProcessInfo = {
  pid: number;
  ppid: number;
  username: string;
  cpu_percent: number;
  memory_percent: number;
  rss_kb: number;
  elapsed_seconds: number;
  state: string;
  role: string;
  job_id: string;
  command: string;
};

export type ScheduleResult = {
  algorithm: string;
  time_quantum: number;
  average_waiting_time: number;
  average_turnaround_time: number;
  average_response_time: number;
  context_switches: number;
  processes: Array<{
    name: string;
    arrival_time: number;
    burst_time: number;
    priority: number;
    start_time: number;
    completion_time: number;
    turnaround_time: number;
    waiting_time: number;
    response_time: number;
  }>;
  gantt: Array<{ process: string; start: number; end: number }>;
};

let csrfToken = "";
const configuredApiBase = (import.meta.env.VITE_API_BASE_URL ?? "").replace(/\/+$/, "");
const API_BASE = configuredApiBase.endsWith("/api")
  ? configuredApiBase
  : `${configuredApiBase}/api`;
export function setCsrfToken(token: string) {
  csrfToken = token;
}

export async function api<T>(path: string, init: RequestInit = {}): Promise<T> {
  const headers = new Headers(init.headers);
  if (init.body && !(init.body instanceof FormData) && !headers.has("Content-Type")) {
    headers.set("Content-Type", "application/json");
  }
  if (init.method && !["GET", "HEAD", "OPTIONS"].includes(init.method.toUpperCase())) {
    headers.set("X-CSRF-Token", csrfToken);
  }

  const response = await fetch(`${API_BASE}${path}`, {    ...init,
    headers,
    credentials: "include",
  });
  if (!response.ok) {
    const body = await response.json().catch(() => null);
    throw new Error(body?.detail ?? `Request failed (${response.status})`);
  }
  return response.json() as Promise<T>;
}
