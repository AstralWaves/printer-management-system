# Report: Features, Learning Outcomes and OS Concepts

**Project:** Setting up a Printer (CUPS Print Server Management Suite)
**Language:** Bash only (every script starts with `#!/bin/bash`, passes `shellcheck`)
**Platform:** Ubuntu 24.04 LTS, CUPS 2.4, virtual printers (cups-pdf + a Bash backend)

Learning outcomes:
**LO1** Print server management · **LO2** Printer configuration · **LO3** Network printing protocols

---

## 1. Feature map

### Part A: server setup (`setup/setup_server.sh`, `setup/setup_client.sh`, `setup/protocol_test.sh`)

| Feature | How it is done | LO | OS concept |
|---|---|---|---|
| Install + start CUPS | `apt-get`, `systemctl enable/restart cups` | LO1 | Daemons, service manager (systemd), init |
| Secure `cupsd.conf` | Generated with a here-doc, `Allow @LOCAL`, `/admin` needs `@SYSTEM`, checked with `cupsd -t`, automatic backup and rollback | LO1 | Configuration files, least privilege |
| Network listener + web admin | `Port 631`, `WebInterface Yes`, `printadmin` added to `SystemGroup` | LO1, LO3 | Sockets, client–server model |
| 3 printers with different queues, defaults, URIs | `lpadmin -p … -v URI -m PPD -o PageSize/Duplex/print-color-mode-default` | LO2 | Device abstraction, device drivers (PPD) |
| Virtual printers | `cups-pdf:/` and `slowfile:/…` (our Bash backend) | LO2 | Device drivers, I/O redirection |
| Printer class | `lpadmin -p X -c Campus-Pool`: jobs go to the first free member | LO1, LO2 | Load balancing, resource pools |
| Network sharing | `printer-is-shared=true`, Avahi (DNS-SD) | LO3 | Service discovery |
| Client VM printing | `setup_client.sh`: IPP and LPD queues plus `lp -h server` | LO3 | Distributed systems, RPC (IPP over HTTP) |
| LPD server | `cups-lpd` started by a systemd **socket** unit (`Accept=yes`, one process per connection) | LO3 | Socket activation, fork per connection |
| SMB | Samba `[printers]` share (`-s`) | LO3 | Interoperability with Windows |
| Protocol comparison + tests | Table, `ipptool` test, real LPD job through `lpd://localhost/…`, optional 9100 netcat sink | LO3 | Protocol layers, ports |
| Nightly cleanup | `/etc/cron.d/printer_system` | LO1 | Job scheduling with cron |

### Protocol comparison (for the viva)

| | IPP | LPD/LPR | SMB | AppSocket/JetDirect |
|---|---|---|---|---|
| Port | 631/tcp | 515/tcp | 445/tcp | 9100/tcp |
| Based on | HTTP | Raw TCP (RFC 1179) | SMB/CIFS | Raw TCP stream |
| Job/printer status | Rich: job states, reasons, attributes | Only a queue listing | Through the Windows spooler | None (one-way) |
| Security | TLS (IPPS) + authentication | None | NTLM/Kerberos | None |
| Discovery | DNS-SD (Bonjour) | – | NetBIOS/WS-Discovery | – |
| Use today | Default, driverless (IPP Everywhere) | Old Unix systems and printers | Windows clients | Sending directly to a network printer |

### Module 1: Smart Print Queue Management (`01_queue_manager.sh`)

| Feature | Command | LO | OS concept |
|---|---|---|---|
| Add a job (through module 2's validation) | `lp -d -n -q -t` | LO1 | Spooling (SPOOL = Simultaneous Peripheral Operations On-Line) |
| Cancel one job / all jobs | `cancel ID`, `cancel -a DEST` | LO1 | Process/job termination |
| Hold / release | `lp -i ID -H hold / resume` | LO1 | Blocked ↔ ready state transitions |
| Change priority | `lp -i ID -q 1-100` | LO1 | Priority scheduling (CUPS orders by priority, then by age) |
| Move job / all jobs | `lpmove ID DEST`, `lpmove SRC DST` | LO1, LO2 | Migration and load balancing between queues |
| Pause / resume, reject / accept | `cupsdisable -r`, `cupsenable`, `cupsreject`, `cupsaccept` | LO1 | Device states. Queue still accepts work while the device is stopped. |
| Simulated **paper jam** | Job titled `JAM`; the backend writes `STATE: +media-jam-error` and exits with code 4 (`CUPS_BACKEND_STOP`), so CUPS stops the queue itself | LO1, LO2 | Interrupts/error reporting from a device driver, exit codes |
| Offline / out of paper / bad device URI | `cupsdisable`/`cupsreject`, broken URI + `ErrorPolicy stop-printer` | LO1 | Fault handling, error policies |
| Recover | Restore the URI, cancel the jammed job, enable and accept | LO1 | Recovery |

### Module 2: File Management & Job History (`02_file_history.sh`)

| Feature | How | LO | OS concept |
|---|---|---|---|
| Validation (exists, regular, readable, non-empty, size limit, MIME type) | `stat`, `file --mime-type`, config limits | LO1 | File system metadata, inodes, permissions |
| Page count | `pdfinfo`, PostScript `%%Page:` lines, text = 60 lines per page | LO2 | File formats |
| spool → lp → archive | Copy to `spool/`, submit, `mv` to `archive/YYYY-MM/` | LO1 | Spooling, atomic rename |
| History DB + status sync | Pipe-separated file; job states read over IPP (`ipptool`, Get-Jobs) | LO1, LO3 | Persistent storage |
| Search by user / printer / date / status / id | `awk` filters | LO1 | Text processing |
| `page_log` parser | Custom `PageLogFormat` with `\|` separators, so `awk -F'\|'` can read it | LO1 | Accounting logs |
| `access_log` report | Counts by IPP operation and by client host | LO1, LO3 | Auditing, IPP operations |
| Reprint | Resubmits the archived copy (quota is charged again); falls back to `lp -i ID -H restart` | LO1 | — |
| Auto-cleanup | `find -mtime +N -delete`, run by cron every night | LO1 | Storage management, cron |

### Module 3: Process Management System (`03_process_manager.sh`)

| Feature | How | LO | OS concept |
|---|---|---|---|
| Process tree of cupsd | `ps -eo pid,ppid,…`, then a breadth-first walk from the cupsd PID using a Bash queue and associative arrays | LO1 | fork/exec, parent–child processes, process tree |
| Job → process mapping | CUPS calls each filter/backend with `argv = printer job user title copies options file`; we parse argv (and child processes inherit their parent's job) | LO1 | Process arguments, pipelines between filters |
| PID, %CPU, %MEM, RSS, elapsed, state | `ps` fields | LO1 | PCB, resource accounting, process states (R, S, T, Z, D) |
| Suspend / resume / kill | `kill -STOP`, `-CONT`, `-TERM`, then `-KILL` after 3 s | LO1 | Signals, graceful versus forced termination |
| Safety check | Only signals descendants of cupsd, never PID 1 or cupsd itself | LO1 | Protection |
| Stuck-job detection | processing + oldest process > `STUCK_SECONDS` → STUCK; a process in state T → SUSPENDED; disabled printer → BLOCKED | LO1 | Starvation, deadlock-like waits, watchdogs |
| `flock` | Every shared data file is written under `flock`; the demo runs 5 workers × 40 increments with and without the lock | LO1 | Race conditions, critical sections, mutual exclusion |

### Module 4: CPU Scheduling Simulator (`04_scheduler_sim.sh`)

| Feature | Detail | OS concept |
|---|---|---|
| Workloads | Textbook sample, manual input, or **real jobs** (arrival = submit time, burst = pages × copies, priority = job priority) | Process model |
| FCFS | Sorted by arrival | Convoy effect |
| SJF (non-preemptive) | Shortest burst among ready jobs | Optimal average waiting time (non-preemptive) |
| SRTF | Recomputed every time unit | Preemption |
| Priority (non-preemptive) | Higher number = more urgent, as in CUPS `-q` | Starvation, aging |
| Round Robin | FIFO ready queue; new arrivals are queued before the preempted job | Time quantum, context switches |
| Output | Text Gantt chart, CT/TAT/WT/RT per job, averages, number of context switches, comparison table, bar chart | Performance metrics |
| Link to CUPS | CUPS is non-preemptive priority + FCFS, because a printer cannot stop in the middle of a page | Real scheduler design |

Verified against the textbook example (5 jobs). Average waiting times: FCFS 11.4, SJF 8.2, SRTF 6.6, Priority 9.4, RR(q=2) 13.0. Average response time is best with RR (2.8).

### Module 5: User Access Control & Print Quota (`05_access_quota.sh`)

| Feature | How | LO | OS concept |
|---|---|---|---|
| Roles admin / staff / guest | Linux groups `printadmin/printstaff/printguest` (`groupadd`, `usermod -aG`, `gpasswd -d`) | LO1 | Users, groups, RBAC |
| Per-printer ACL | `lpadmin -p P -u allow:root,@group…` (enforced by CUPS even if the toolkit is bypassed) | LO1, LO2 | Access control lists |
| Operation policies | `<Policy default>` and `<Policy campus>` in cupsd.conf; `printer-op-policy=campus` on Lab-Color, so only admins can hold/move jobs there | LO1 | Authorization policies |
| CUPS quotas | `lpadmin -o job-quota-period=86400 -o job-page-limit=N` | LO1 | Resource limits |
| Script quotas | Per role, per 30 days, in `quota.db` (updated under `flock`), checked before submission | LO1 | Resource accounting |
| Block a user | Removed from every role group, so the CUPS ACLs and the script both refuse the user | LO1 | Revocation |
| Access test | Checks both layers; the CUPS check submits a real held job as that user, then cancels it | LO1 | Defense in depth |
| Audit log | Every action, denial, signal and error: `time\|user\|module\|ACTION\|details` | LO1 | Auditing, accountability |

### Terminal presentation (`lib/common.sh`, `dashboard.sh`)

Colors come from `tput setaf`, and the box tables have widths computed without ANSI codes. Status dots are green, yellow or red. Banners use double-line boxes, and ASCII bars switch from green to yellow to red at 70 % and 90 %.
The dashboard is drawn off-screen first, then printed in one go to avoid flicker. Press `q` to quit, or run `watch -c -n 3 dashboard.sh -1`.

---

## 2. Bash features used (where to point in the viva)

| Feature | Example |
|---|---|
| Functions, local variables, return codes | Every module, e.g. `submit_job` |
| Indexed arrays | `PROC_ROWS`, `G_NAME/G_START/G_END` (Gantt) |
| Associative arrays | `ROLE_GROUP`, `PRINTER_ROLES`, `CHILDREN` (process tree) |
| `case` menus | Every module's `menu()` |
| `getopts` | Every script, e.g. `-q ID:PRIO`, `-e DEST:jam` |
| Here-docs | cupsd.conf, systemd units, smb.conf, menus |
| Traps | `ERR` in setup, `EXIT` for temp files, `TERM` in the backend (cancel), cursor restore in the dashboard |
| Exit codes | Backend 0/1/4, `check`/`check_fail` in the demo |
| `flock` | `append_locked`, `with_lock` in `lib/common.sh` |
| Process substitution / `mapfile` | `done < <(list_jobs)`, `mapfile -t ORDER` |
| Regex | `[[ $uri =~ delay=([0-9]+) ]]` + `BASH_REMATCH` |
| Dynamic scoping | `next_arrival` reads the caller's local `FIN` array |
| `/dev/tcp` | `port_listening` fallback |

---

## 3. Likely viva questions

1. **What is spooling, and where is the spool?** Jobs are written to disk (`/var/spool/cups`, plus our own `spool/`) so a slow device does not block users. cupsd feeds the device later.
2. **What happens when you run `lp file`?** The client sends IPP Create-Job and Send-Document to cupsd on port 631 (or the local socket). cupsd queues the job, forks the filter chain and the backend, connects them with pipes, writes page_log/access_log, and the job is completed.
3. **Why is CUPS non-preemptive?** A page cannot be half printed and resumed later. Priority only changes which job starts next.
4. **What is a printer class?** A pool of printers behind one queue name. A job goes to the first idle member.
5. **SIGSTOP versus SIGTERM versus SIGKILL?** STOP pauses the process (it cannot be caught) and CONT continues it. TERM asks the process to exit (our backend traps it and cleans up). KILL ends it immediately (it cannot be caught).
6. **Why flock?** Several processes do read-modify-write on the same file. Without a lock, updates are lost (the demo shows this). `flock` makes the critical section mutually exclusive.
7. **Two layers of access control: why both?** The CUPS ACL works even if someone runs `lp` directly. The script layer adds role-based quotas, friendly messages and auditing.
8. **IPP versus LPD?** IPP runs over HTTP, has rich job status, supports TLS and authentication, and is driverless. LPD is old, has no security and gives almost no feedback.
9. **How does the job → process mapping work?** CUPS passes the job id as argv[1] to every filter and backend. We read argv with `ps`, and child processes inherit their parent's job id.
10. **How is a paper jam simulated in a realistic way?** The backend reports `STATE: +media-jam-error` and exits with `CUPS_BACKEND_STOP` (4). CUPS itself then stops the queue, exactly as it would with a real driver.
