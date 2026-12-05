# PrintOS Web Integration Plan

## Goal

Add a responsive web interface and a documented HTTP boundary around the
existing CUPS/Bash suite while preserving its CLI workflows, job execution,
queue state, access checks, quota checks, and scheduling algorithms.

## Delivery status

The web adapter, additive SQL persistence, React interface, and deployment
instructions have been implemented without replacing the existing CUPS or
flat-file stores. Local verification currently includes six passing API tests,
a successful TypeScript production build, and a browser render check of the
login screen. The API was not running during the browser check. API tests mock
the privileged bridge; live Bash/CUPS/systemd integration remains unverified
because this workstation is Windows without those Linux services. Treat Linux
end-to-end gates below as pending, not passed.

## Proposed architecture

1. **Existing operations remain in place.** CUPS owns printers and live jobs;
   the Bash modules remain authoritative for submission validation, role and
   quota checks, archive/history behavior, queue controls, process controls,
   and scheduling.
2. **Linux-hosted API adapter.** Use a lightweight Python HTTP service with
   typed request/response models. It must use fixed command argument lists,
   strict validation, bounded file access, and no shell interpolation.
   Read-only CUPS views should prefer a stable IPP integration; existing
   mutating module CLIs should be invoked only through an allowlisted adapter.
3. **Web UI.** React + TypeScript + Vite with a reusable dashboard layout,
   API client, loading/error/empty states, and route-level authorization.
   Charts visualize API-returned values only.
4. **SQL persistence.** Introduce migrations and a `DATABASE_URL` boundary
   only for web-owned identity/session/audit data or other explicitly approved
   records. Preserve the existing text-file stores until an import, authority,
   rollback, and CLI compatibility strategy is agreed. SQLite is suitable for
   a single-server development profile; PostgreSQL is the production option.
5. **Authentication and authorization.** Do not add a public registration
   flow until the POSIX identity mapping is decided. Protect all non-public
   routes; enforce authorization in the API, not only in the UI. Keep
   printer/process administration separate from ordinary user actions.

## Endpoint mapping (proposed, capability constrained)

| API group | Existing source | Scope |
|---|---|---|
| `GET /api/printers` | CUPS destination listings | Real printer/class state only. |
| `GET /api/jobs` | `list_jobs` / CUPS IPP | Active queue only; do not invent completed-job fields. |
| `POST /api/jobs` | `02_file_history.sh` submission flow | Accept a server-staged upload only after identity, file, destination, quota, and CUPS checks are defined. |
| `POST /api/jobs/{id}/cancel` | queue module / CUPS | Owner/admin authorization before dispatch. |
| `GET /api/history` | `job_history.db` plus CUPS sync | Preserve the existing history format until a migration is approved. |
| `GET /api/processes` | process module | Linux-only live process data; omit on unsupported hosts rather than return fake metrics. |
| `POST /api/scheduling/run` | existing scheduler module | Machine-readable results from the existing algorithms; validate workloads/quantum and return the actual Gantt/metrics. |
| `GET /api/dashboard` | CUPS, history, quota, host metrics | Return only available values and explicit availability for host metrics. |
| Authentication/user/quota endpoints | No current counterpart | Blocked pending identity design and authorization contract. |
| Printer creation/edit and host settings | Setup/CUPS admin | Exclude from normal-user API; require a separately designed admin-only capability. |

## Delivery sequence and quality gates

### Phase 1 — Analysis and decisions

- Record verified architecture, runtime assumptions, current data stores,
  commands, supported algorithms, and integration constraints.
- Decide web-account to Linux-user mapping, registration policy, database
  authority, API execution identity, and deployment target.
- **Gate:** no implementation relies on assumed routes, synthetic state, or an
  unapproved privilege/account-creation model.

### Phase 2 — Machine-readable contracts

- Define API schemas and errors for verified CUPS state, history, scheduling,
  and process views.
- Add machine-readable output to the existing scheduling interface rather
  than scraping terminal formatting.
- Define safe subprocess allowlists, timeouts, file staging limits, and
  request-to-backend identity propagation.
- **Gate:** CLI behavior remains unchanged; adapter tests verify exact
  arguments and reject invalid/untrusted input.

### Phase 3 — Persistence and authentication

- Add SQL models/migrations only for the records designated as web-owned.
- Implement password hashing, secure session/token handling, role checks,
  and explicit identity mapping.
- Preserve existing role/quota/history data and require deliberate migration
  if SQL is later chosen as their authority.
- **Gate:** authentication, authorization, transactions, migration rollback,
  and existing CLI compatibility are tested.

### Phase 4 — API integration

- Implement read-only printer/job/dashboard/history endpoints first.
- Add permitted job submission/cancellation and scheduling only after the
  authorization contract is operational.
- Add OpenAPI documentation and centralized error handling.
- Add server-sent events only if polling is insufficient and a real update
  source is available.
- **Gate:** API integration tests run on a Linux host with CUPS and confirm
  state against CUPS and existing history files.

### Phase 5 — Frontend

- Build shared design system, responsive layout, authentication screens, and
  data-backed dashboard.
- Add queue, printer, history, process, scheduling, quota/access, analytics,
  monitoring, and settings views only where the API exposes real supported
  data/actions.
- **Gate:** UI tests cover route rendering, validation, loading/error/empty
  states, and authorization; no chart or KPI uses hardcoded operational data.

### Phase 6 — Deployment, documentation, and end-to-end validation

- Document Linux installation, environment variables, database migrations,
  startup/shutdown, service permissions, and frontend build/hosting.
- Verify submission → CUPS queue → persistent toolkit history → status sync;
  verify scheduler parity with the CLI.
- Run existing `tests/demo.sh` and targeted API/frontend suites on a supported
  Linux/CUPS installation.
- **Gate:** report verified behavior separately from features blocked by
  missing host capabilities.

## Environment constraint

The current development environment is Windows without Bash/CUPS/Docker. It
can support source editing and frontend/API unit tests, but it cannot validate
the live CUPS adapter, systemd deployment, process tree, POSIX identity, or
Linux signal behavior. A Linux VM or Ubuntu/Debian test host is required for
those acceptance tests.

## Resolved decisions

The user confirmed pre-provisioned POSIX users, SQLite for local development,
PostgreSQL as the production option, and availability of a Linux/CUPS host for
later integration validation. The implementation uses those choices; the
host-specific validation is still outstanding.
