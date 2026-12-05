# Architecture: CUPS Print Server Management Suite

## 1. Big picture

```mermaid
flowchart LR
    subgraph Clients["Client machines / VMs"]
        C1["Ubuntu client<br/>lp, lpr (IPP)"]
        C2["Legacy client<br/>LPD (port 515)"]
        C3["Windows client<br/>SMB (Samba)"]
        C4["Bonjour browser<br/>mDNS 5353/udp"]
    end

    subgraph Server["Print server VM (Ubuntu)"]
        direction TB
        subgraph Toolkit["Bash toolkit  /opt/printer_system"]
            MAIN["printer.sh<br/>main menu"]
            LIB["lib/common.sh<br/>colors, tables, logger,<br/>validation, flock"]
            QLIB["lib/quota.sh<br/>roles + page quota"]
            M1["01_queue_manager.sh"]
            M2["02_file_history.sh"]
            M3["03_process_manager.sh"]
            M4["04_scheduler_sim.sh"]
            M5["05_access_quota.sh"]
            DASH["dashboard.sh"]
            SETUP["setup/*.sh<br/>Part A"]
            DATA[("data/ logs/ spool/<br/>archive/ output/ locks/")]
        end
        subgraph CUPS["CUPS"]
            CUPSD["cupsd scheduler<br/>:631 IPP"]
            LPD["cups-lpd<br/>:515 (systemd socket)"]
            FILT["filters<br/>pdftops, texttopdf, gs"]
            BE1["cups-pdf backend"]
            BE2["slowfile backend<br/>(Bash)"]
            CONF[("/etc/cups/<br/>cupsd.conf, printers.conf,<br/>classes.conf, ppd/")]
            LOGS[("/var/log/cups/<br/>page_log, access_log,<br/>error_log")]
        end
        AVAHI["avahi-daemon"]
        SMB["smbd (optional)"]
    end

    subgraph Printers["Virtual printers"]
        P1["Office-PDF<br/>PDF files"]
        P2["Lab-Color<br/>slow file device"]
        P3["Library-BW<br/>slow file device"]
        CL["Class Campus-Pool<br/>= Lab-Color + Library-BW"]
    end

    C1 -- "IPP 631" --> CUPSD
    C2 -- "LPD 515" --> LPD --> CUPSD
    C3 -- "SMB 445" --> SMB --> CUPSD
    C4 -. "discovers" .-> AVAHI
    AVAHI -. "advertises queues" .- CUPSD

    MAIN --> M1 & M2 & M3 & M4 & M5 & DASH
    M1 & M2 & M3 & M4 & M5 & DASH --> LIB
    M2 & M5 & DASH --> QLIB
    M1 & M2 & M5 -- "lp, lpadmin, lpmove,<br/>cancel, cupsenable…" --> CUPSD
    M3 -- "ps, kill -STOP/-CONT" --> FILT & BE2
    M2 -- "parse" --> LOGS
    M1 & M2 & M3 & M5 -- "flock" --> DATA
    SETUP -- "writes" --> CONF

    CUPSD --> FILT --> BE1 & BE2
    BE1 --> P1
    BE2 --> P2 & P3
    CL --> P2 & P3
```

## 2. How a print job flows (what module 3 shows)

```mermaid
sequenceDiagram
    participant U as User / module 2
    participant V as validate + quota (Bash)
    participant D as cupsd
    participant F as filter chain
    participant B as backend (slowfile)
    U->>V: file, printer, copies, priority
    V->>V: type/size check, role check, quota check (flock)
    V->>D: lp -d PRINTER -q PRIO (IPP Create-Job + Send-Document)
    D->>D: queue by priority then age (spooler)
    D->>F: fork+exec filters (argv: printer job user title copies opts file)
    F->>B: pipe (PostScript/PCL data)
    B-->>D: stderr "INFO:", "STATE:", "PAGE:" messages
    B->>B: write output file, sleep per second (simulated device)
    B-->>D: exit 0 (OK) / 1 (FAILED) / 4 (STOP = paper jam)
    D->>D: page_log + access_log, job completed
```

## 3. Folder tree

```
printer_system/
├── printer.sh                    # main menu (installed as /usr/local/bin/printer-suite)
├── README.md
├── .shellcheckrc                 # lets shellcheck follow the "source" lines
├── lib/
│   ├── common.sh                 # colors, tables, banners, bars, logger, validation, flock, CUPS helpers
│   └── quota.sh                  # roles (admin/staff/guest) and per-user page quota
├── modules/
│   ├── 01_queue_manager.sh       # Module 1: add/cancel/hold/release/priority/move, pause, error simulation
│   ├── 02_file_history.sh        # Module 2: validation, spool/archive, history, page_log/access_log, reprint, cleanup
│   ├── 03_process_manager.sh     # Module 3: job→process map, PIDs, CPU/MEM, STOP/CONT/KILL, stuck jobs, flock demo
│   ├── 04_scheduler_sim.sh       # Module 4: FCFS, SJF, SRTF, Priority, RR, Gantt chart, comparison
│   ├── 05_access_quota.sh        # Module 5: lpadmin -u ACLs, groups, roles, quotas, op-policies, audit
│   └── dashboard.sh              # live dashboard (loop or watch)
├── setup/
│   ├── setup_server.sh           # Part A: install + configure CUPS, printers, class, LPD, Samba, cron
│   ├── setup_client.sh           # client VM: IPP/LPD queues to the server + test prints
│   └── protocol_test.sh          # IPP vs LPD vs SMB vs AppSocket vs mDNS: table + live tests
├── backend/
│   └── slowfile                  # CUPS backend written in Bash (simulated slow printer, paper jam)
├── config/
│   ├── settings.conf             # all tunables (limits, roles, quotas, ACL map)
│   ├── printers.conf             # printer definitions used by setup
│   └── get-jobs-priority.test    # ipptool request file (reads job priority/state over IPP)
├── tests/
│   └── demo.sh                   # full test scenario with PASS/FAIL summary
└── docs/
    ├── ARCHITECTURE.md           # this file
    ├── SETUP_GUIDE.md            # step-by-step server + client setup with expected output
    └── REPORT.md                 # feature → learning outcome → OS concept (viva notes)
```

Runtime data created by setup (under `/opt/printer_system/`):

```
data/job_history.db   id|datetime|user|printer|title|pages|copies|archived_file|status|priority
data/quota.db         user|pages_used|period_start_epoch
data/roles.db         user|role
logs/system.log       [time] [LEVEL] [module] [user] message
logs/audit.log        time|user|module|ACTION|details
spool/                staged copy of a file while it is being submitted
archive/YYYY-MM/      copy of every printed file (used by reprint)
output/<printer>/     what the simulated printers "printed"
locks/                flock lock files
```

## 4. Design decisions

| Decision | Why |
|---|---|
| One shared library (`lib/common.sh`) | Same look and the same safety rules in every module, and no repeated code. |
| Plain pipe-separated files, not a database | Easy to read with `cat`, `grep` and `awk`, and easy to explain in the viva. |
| `flock` around every write to a shared file | Several modules and the cron job can run at the same time without corrupting data. |
| Two layers of access control (CUPS ACL + script roles) | CUPS enforces the rules even when someone bypasses the toolkit (`lp -U bob`). The script layer adds role quotas and clearer messages. |
| A custom Bash backend (`slowfile`) | Jobs stay in "processing" long enough to show processes, signals, stuck jobs and paper jams without real hardware. |
| Every module has a menu **and** `getopts` flags | Menus for humans, flags for `tests/demo.sh` and cron. |
| `set -euo pipefail` + traps | Scripts fail early with a clear message instead of running on with bad data. |
