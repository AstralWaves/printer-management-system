# PrintOS Backend Analysis

## Scope and evidence

Reviewed the complete project tree present in the workspace, including the
shared Bash libraries, all five management modules, the live dashboard, setup
scripts, configuration, simulator backend, test scenario, and existing
documentation. The project is a CUPS print-server management suite; there is no
web application, HTTP API, application database, authentication service, or
frontend dependency manifest in the current tree.

The implementation targets Ubuntu/Debian with Bash, CUPS, and system utilities.
The current workstation is Windows and has Python and Node.js, but no Bash,
CUPS tools, or Docker available in PATH. Consequently, it cannot exercise
live CUPS behavior here.

## Architecture and technology

- **Core:** Bash scripts with `set -euo pipefail`; shared functions and
  configuration are loaded from `lib/common.sh` and `config/settings.conf`.
- **Runtime:** Ubuntu/Debian, CUPS 2.4, systemd (with some setup fallbacks),
  `lp`/`lpstat`/`lpadmin`, `ipptool`, Linux users/groups, `flock`, and `/proc`.
- **Job execution:** CUPS owns the actual print queue, destination state,
  scheduling, filtering, and print execution. The toolkit submits commands to
  CUPS and does not implement a replacement spooler.
- **Deployment:** `setup/setup_server.sh` copies the suite to
  `/opt/printer_system`, installs the `slowfile` backend, configures CUPS,
  creates virtual destinations, roles, and a cron cleanup task.
- **Web integration implication:** an HTTP service must run on the Linux print
  server and use an explicitly restricted adapter to call existing modules or
  read CUPS state. The Windows development machine cannot host or validate the
  real print-service integration.

## Modules and existing business logic

| Area | Source | Current capability and behavior |
|---|---|---|
| Main menu and quick status | `printer.sh` | Routes to modules, checks CUPS, reports destinations and queue counts. |
| Queue/printer control | `modules/01_queue_manager.sh` | Lists queues/jobs; cancels, holds/releases, reprioritizes, moves jobs; accepts/rejects/pauses/resumes destinations; supports error simulation and recovery. Uses CUPS commands. |
| File submission and history | `modules/02_file_history.sh` | Checks file type/size/readability and estimates pages; verifies destination, accepting state, Linux identity, role, and quota; stages a copy; submits through `lp`; archives the file; records a pipe-delimited history entry; syncs status from CUPS. |
| Process management | `modules/03_process_manager.sh` | Walks descendants of `cupsd`, maps filters/backends to jobs, reports process/resource information, signals only CUPS descendants, detects stuck jobs, and demonstrates `flock`. Depends on Linux `/proc`, `ps`, and signals. |
| CPU scheduling simulator | `modules/04_scheduler_sim.sh` | Implements FCFS, non-preemptive SJF, SRTF, non-preemptive priority (higher number first), and Round Robin. Accepts sample, manual, or history workloads and calculates CT/TAT/WT/RT, Gantt segments, averages, and context switches. The algorithm is separate from CUPS scheduling and currently prints terminal-oriented output only. |
| Access and quota | `modules/05_access_quota.sh`, `lib/quota.sh` | Maps roles to Linux groups and a pipe-delimited role file, applies CUPS ACLs/quotas, checks script quotas, assigns/blocks users, audits actions. Role and quota files are protected with `flock`. |
| Dashboard | `modules/dashboard.sh` | Combines CUPS state, queue jobs, quota/history files, host load, and audit-log tail in a periodically refreshed terminal view. |
| Simulated printer | `backend/slowfile` | CUPS backend that writes output to files, delays completion, and reports a simulated jam using CUPS backend exit code 4. |
| Setup and protocols | `setup/*.sh` | Installs/configures CUPS, virtual printers and a class, IPP/LPD/optional SMB, and a protocol comparison/test flow. Setup mutates host-level system files/services and must not be exposed as ordinary web operations. |

## Data and persistence

- The authoritative live printer and active-job state is CUPS, queried through
  `lpstat` and IPP (`ipptool`).
- Toolkit job history is `data/job_history.db`, a pipe-delimited text file,
  **not** a relational database. It records job id, submission time, user,
  destination, title, page/copy counts, archived-file path, status, and
  priority. CUPS remains the source of truth for active execution status.
- Roles and quotas are stored in `data/roles.db` and `data/quota.db`; these too
  are pipe-delimited files, not SQL databases. The live configuration also
  carries role quotas, destination-role mappings, file limits, and cleanup
  settings.
- System and audit events are append-only text logs under the configured
  `PS_HOME`. All shared-file mutation uses `flock` helpers.
- Spool, archive, and simulated output are filesystem data. Archived files are
  used by the existing reprint flow and are deleted by configured retention
  cleanup.
- There are no persisted user credentials. Existing roles are tied to Linux
  users/groups; identity and authentication therefore need an explicit
  design before a web registration flow can be safely implemented.

## Existing CLI/API contract

The modules provide command-line options rather than HTTP contracts. Examples
include:

- Queue list/control: `modules/01_queue_manager.sh -l`, `-c ID`, `-H ID`,
  `-R ID`, `-q ID:PRIORITY`, `-p DEST`, `-r DEST`, `-e DEST:TYPE`, `-f DEST`.
- File submit/history: `modules/02_file_history.sh -s FILE -d DEST` with
  optional user/copy/priority/title arguments, `-f FILTERS`, `-r JOBID`, `-y`.
- Process inspection/control: `modules/03_process_manager.sh -l`, `-j ID`,
  `-d`; process signals are privileged.
- Scheduler: `modules/04_scheduler_sim.sh -a ALGORITHM -s WORKLOAD -q QUANTUM`.
- Access/quota: `modules/05_access_quota.sh -s`, `-Q`, `-L`, and administrative
  role/quota operations.

There are no existing HTTP endpoints to document or call. Some command
outputs are terminal tables and colored text, so parsing them as a stable API
would be brittle. The simulator also has no JSON output mode. A web adapter
must either add a deliberate machine-readable contract to the relevant
existing module or use a direct, typed CUPS integration where appropriate;
it must not emulate missing functionality with fabricated values.

## Constraints and risks to resolve

1. **Identity boundary:** the current backend expects POSIX users and
   authorizes with Linux groups/role files plus CUPS ACLs. A SQL web account is
   not automatically a valid backend user. Registration must not silently
   create privileged OS accounts or bypass CUPS checks.
2. **Privilege boundary:** queue control, role changes, process signals,
   CUPS configuration, and some logs require elevated host permissions.
   Never pass arbitrary request strings to a shell or provide a general
   root-command endpoint. Keep host setup and service administration out of
   normal API routes.
3. **Storage migration:** replacing the pipe-delimited history/quota/roles
   stores in place risks breaking CLI workflows and existing data. Any SQL
   persistence should initially be additive and clearly identify which store
   is authoritative; migration/import and rollback need a separate explicit
   design.
4. **Linux-only behavior:** CUPS, system users/groups, `flock`, process
   signaling, and `/proc` prevent full end-to-end testing on the current
   Windows environment.
5. **Current feature gaps:** no authentication/password support, HTTP API,
   database migrations, realtime event stream, user file-upload endpoint, or
   per-user web authorization exists. Printer editing/creation is a host
   administration function, not an ordinary queue operation.
6. **Algorithm parity:** current supported algorithms are exactly FCFS, SJF,
   SRTF, priority, and RR. Preemptive priority is not implemented. The web
   simulator must return results produced by the existing algorithm code and
   present the same priority direction and metric definitions.

## Integration boundary recommendation

Preserve the current CUPS and Bash modules as the operational backend. Add a
separate, same-host HTTP adapter and frontend only after settling how web
identities map to POSIX users and how the service receives the minimum
permissions it needs. Keep existing flat-file history/role/quota behavior
working during the first integration increment. Add SQL persistence only for
new web-owned records or a separately approved migration; do not claim that
the current print history has moved into SQL unless it actually has.

