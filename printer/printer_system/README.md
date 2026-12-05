# CUPS Print Server Management Suite (Bash)

Operating Systems project: **Setting up a Printer**.
A network print server built on CUPS and managed by a modular toolkit written **only in Bash**.
It uses virtual printers, so no printer hardware is needed.

## Quick start (Ubuntu/Debian VM)

```bash
unzip printer_system.zip && cd printer_system
chmod +x printer.sh modules/*.sh setup/*.sh tests/*.sh backend/slowfile
sudo ./setup/setup_server.sh        # Part A (add -s for Samba)
sudo printer-suite                  # main menu
sudo /opt/printer_system/tests/demo.sh   # full test scenario
```

On a second VM: `sudo ./setup/setup_client.sh -s <server-ip>`

## What is inside

| Part | Script | Highlights |
|---|---|---|
| A | `setup/setup_server.sh` | CUPS + secured cupsd.conf, 3 printers, class, LPD socket, Avahi, Samba, cron |
| A | `setup/setup_client.sh` | client queues over IPP and LPD + test prints |
| A | `setup/protocol_test.sh` | IPP / LPD / SMB / AppSocket / mDNS comparison + live tests |
| 1 | `modules/01_queue_manager.sh` | add, cancel, hold, release, priority, move, pause, error simulation, recover |
| 2 | `modules/02_file_history.sh` | file validation, spool/archive, history search, page_log/access_log, reprint, cleanup |
| 3 | `modules/03_process_manager.sh` | job → process map, CPU/MEM, STOP/CONT/KILL, stuck jobs, flock race demo |
| 4 | `modules/04_scheduler_sim.sh` | FCFS, SJF, SRTF, Priority, RR, Gantt chart, comparison |
| 5 | `modules/05_access_quota.sh` | ACLs (`lpadmin -u`), groups/roles, CUPS + script quotas, op-policies, audit |
| — | `modules/dashboard.sh` | live dashboard (`q` to quit) |
| — | `backend/slowfile` | CUPS backend in Bash: slow device, paper jam, stuck job |

Every module works as a menu (`sudo printer-suite`) **and** from the command line (`-h` shows the options), e.g.

```bash
sudo modules/02_file_history.sh -s report.pdf -d Lab-Color -u alice -q 80
sudo modules/01_queue_manager.sh -e Lab-Color:jam      # then -f Lab-Color to recover
sudo modules/03_process_manager.sh -l
modules/04_scheduler_sim.sh -a all -s "0,8,20;1,4,60;2,9,10"
```

## Documents

* `docs/ARCHITECTURE.md`: Mermaid architecture + job-flow diagrams, folder tree, design decisions
* `docs/SETUP_GUIDE.md`: server + client setup, verification commands with expected output, troubleshooting
* `docs/REPORT.md`: every feature mapped to the learning outcomes and OS concepts, with likely viva questions
* `docs/WEB_SETUP.md`: Linux web API/frontend installation and identity/security boundary
* `docs/web-integration-analysis.md`: source-backed analysis of the current backend
* `docs/web-integration-plan.md`: phased integration plan and acceptance gates

## Web application

The optional `backend/` FastAPI adapter and `frontend/` React application expose
the existing CUPS/Bash behavior over HTTP. The adapter runs on the Linux print
server, uses a constrained root bridge for existing privileged operations, and
does not replace the toolkit's job-history, role, or quota files. See
`docs/WEB_SETUP.md` for deployment, account provisioning, and validation.

## Configuration

All limits, roles, quotas and the printer → role map are in `config/settings.conf`.
Printer definitions are in `config/printers.conf`.
