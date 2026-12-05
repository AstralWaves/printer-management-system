#!/bin/bash
# =============================================================================
#  modules/03_process_manager.sh  -  MODULE 3: Process Management System
#
#  When CUPS prints a job, cupsd fork()s + exec()s a chain of processes:
#        cupsd ──> filter(s) ──> backend        (connected by pipes)
#  CUPS passes  argv = [printer|uri, JOB-ID, USER, TITLE, COPIES, OPTIONS, FILE]
#  so we can map every process back to its print job by reading its argv.
#
#  Features: process tree of cupsd, PID/CPU/MEM/elapsed per job, suspend
#  (SIGSTOP), resume (SIGCONT), kill (SIGTERM -> SIGKILL), stuck-job detection,
#  and a flock race-condition demo (critical section on a shared file).
#
#  CLI usage:
#    03_process_manager.sh -l           list CUPS processes
#    03_process_manager.sh -j ID        processes of one job
#    03_process_manager.sh -s PID | -c PID | -k PID    stop | continue | kill
#    03_process_manager.sh -S ID | -C ID               suspend | resume a whole job
#    03_process_manager.sh -d           detect stuck jobs
#    03_process_manager.sh -x           flock race-condition demo
# =============================================================================
set -euo pipefail
export PS_MODULE="process"
# shellcheck source=../lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/common.sh"
ensure_dirs

# -----------------------------------------------------------------------------
# Build the process table of cupsd and all its descendants.
# Result: array PROC_ROWS with "pid|ppid|user|cpu|mem|rss|etimes|stat|role|job|cmd"
# -----------------------------------------------------------------------------
cupsd_pid() { pgrep -x cupsd | head -n1; }

declare -a PROC_ROWS=()
collect_processes() {
    PROC_ROWS=()
    local root
    root=$(cupsd_pid) || true
    [[ -n "$root" ]] || { msg_err "cupsd is not running"; return 1; }

    # 1) children map: CHILDREN[ppid]="pid pid ..."
    local -A CHILDREN=() LINE=() JOBOF=()
    local pid ppid rest
    while read -r pid ppid rest; do
        CHILDREN[$ppid]+="$pid "
        LINE[$pid]="$ppid $rest"
    done < <(ps -eo pid=,ppid=,user=,pcpu=,pmem=,rss=,etimes=,stat=,args=)

    # 2) breadth-first walk from cupsd (queue = Bash array)
    local -a queue=("$root")
    local cur user cpu mem rss et st args role job
    local -a tok
    while ((${#queue[@]})); do
        cur=${queue[0]}; queue=("${queue[@]:1}")
        # shellcheck disable=SC2206
        queue+=(${CHILDREN[$cur]:-})
        read -r ppid user cpu mem rss et st args <<<"${LINE[$cur]}"
        read -r -a tok <<<"$args"
        role="helper"; job="${JOBOF[$ppid]:--}"
        case "$args" in
            /usr/sbin/cupsd*|cupsd*) role="scheduler"; job="-" ;;
            *"/cups/backend/"*)  role="backend" ;;
            *"/cups/filter/"*) role="filter" ;;
            *cups-lpd*) role="lpd" ;;
            *cups-pdf*) role="backend" ;;
        esac
        # argv parsing: scripts show "/bin/bash /path/script JOB USER ...",
        # binaries show "PRINTER JOB USER ..."
        if [[ "$role" == backend || "$role" == filter ]]; then
            local skip=1
            [[ "${tok[0]}" == */bash || "${tok[0]}" == */sh || "${tok[0]}" == bash ]] && skip=2
            if [[ "${tok[$skip]:-}" =~ ^[0-9]+$ ]]; then job=${tok[$skip]}; fi
        fi
        JOBOF[$cur]=$job
        args=${args//|//}
        PROC_ROWS+=("$cur|$ppid|$user|$cpu|$mem|$rss|$et|$st|$role|$job|${args:0:60}")
    done
}

fmt_time() { printf '%02d:%02d' $(($1 / 60)) $(($1 % 60)); }
state_word() {
    case "$1" in
        T*|t*) echo "${C_RED}stopped${C_RESET}" ;;
        R*) echo "${C_GREEN}running${C_RESET}" ;;
        S*|I*) echo "sleeping" ;;
        Z*) echo "${C_RED}zombie${C_RESET}" ;;
        D*) echo "${C_YELLOW}disk-wait${C_RESET}" ;;
        *) echo "$1" ;;
    esac
}

show_processes() {   # show_processes [JOBID]
    local filter=${1:-} r pid ppid user cpu mem rss et st role job cmd
    collect_processes || return 1
    local -a rows=()
    for r in "${PROC_ROWS[@]}"; do
        IFS='|' read -r pid ppid user cpu mem rss et st role job cmd <<<"$r"
        [[ -n "$filter" && "$job" != "$filter" ]] && continue
        rows+=("$pid|$ppid|$user|$role|$job|$cpu|$mem|$((rss / 1024)) MB|$(fmt_time "$et")|$(state_word "$st")|$cmd")
    done
    section "CUPS process tree ${filter:+for job $filter} (cupsd + descendants)"
    table_print "PID|PPID|User|Role|Job|%CPU|%MEM|RSS|Elapsed|State|Command" "${rows[@]}"
}

job_pids() {  # job_pids ID -> PIDs (backend, filters, their children) of a job
    collect_processes >/dev/null || return 1
    local r pid job role
    for r in "${PROC_ROWS[@]}"; do
        IFS='|' read -r pid _ _ _ _ _ _ _ role job _ <<<"$r"
        [[ "$job" == "$1" && "$role" != scheduler ]] && echo "$pid"
    done
    return 0
}

# Only signal processes that belong to the CUPS tree (safety check).
is_cups_child() {
    local r pid role
    collect_processes >/dev/null || return 1
    for r in "${PROC_ROWS[@]}"; do
        IFS='|' read -r pid _ _ _ _ _ _ _ role _ <<<"$r"
        [[ "$pid" == "$1" && "$role" != scheduler ]] && return 0
    done
    return 1
}

send_signal() {  # send_signal PID SIGNAL
    local pid=$1 sig=$2
    is_pos_int "$pid" || { msg_err "PID must be a number"; return 1; }
    is_cups_child "$pid" || { msg_err "PID $pid is not a CUPS filter/backend - refusing"; return 1; }
    kill "-$sig" "$pid" && msg_ok "Sent SIG$sig to $pid"
    audit "SIGNAL" "pid=$pid sig=$sig"
}
kill_process() {  # polite first (TERM), forceful after 3 s (KILL)
    local pid=$1
    send_signal "$pid" TERM || return 1
    for _ in 1 2 3; do kill -0 "$pid" 2>/dev/null || { msg_ok "Process $pid ended"; return 0; }; sleep 1; done
    kill -KILL "$pid" 2>/dev/null && msg_warn "Process $pid did not stop - sent SIGKILL"
    return 0
}
signal_job() {  # signal_job ID STOP|CONT
    local id=$1 sig=$2 p n=0
    is_pos_int "$id" || { msg_err "Job id must be a number"; return 1; }
    for p in $(job_pids "$id"); do kill "-$sig" "$p" 2>/dev/null && n=$((n + 1)); done
    ((n > 0)) || { msg_err "Job $id has no running processes (is it printing?)"; return 1; }
    msg_ok "SIG$sig sent to $n process(es) of job $id"
    audit "SIGNAL_JOB" "job=$id sig=$sig procs=$n"
}

# -----------------------------------------------------------------------------
# Stuck-job detection
#   STUCK     : job is processing and its oldest process runs > STUCK_SECONDS
#   SUSPENDED : one of its processes is in state T (SIGSTOP)
#   BLOCKED   : job waits on a disabled printer
# -----------------------------------------------------------------------------
detect_stuck() {
    collect_processes >/dev/null || return 1
    local -A AGE=() STOPPED=()
    local r pid et st role job id dest user state verdict found=0
    for r in "${PROC_ROWS[@]}"; do
        IFS='|' read -r pid _ _ _ _ _ et st role job _ <<<"$r"
        [[ "$job" == "-" || "$role" == scheduler ]] && continue
        ((et > ${AGE[$job]:-0})) && AGE[$job]=$et
        [[ "$st" == T* ]] && STOPPED[$job]=1
    done
    local -a rows=()
    while IFS='|' read -r id dest user _ state _ _; do
        verdict="$(badge ok "ok")"
        if [[ -n "${STOPPED[$id]:-}" ]]; then
            verdict="$(badge warn "SUSPENDED (SIGSTOP)")"; found=1
        elif [[ "$state" == processing ]] && ((${AGE[$id]:-0} > STUCK_SECONDS)); then
            verdict="$(badge bad "STUCK > ${STUCK_SECONDS}s")"; found=1
        elif [[ "$state" != held && "$(printer_state "$dest")" == disabled ]]; then
            verdict="$(badge bad "BLOCKED (printer stopped)")"; found=1
        fi
        rows+=("$id|$dest|$user|$state|$(fmt_time "${AGE[$id]:-0}")|$verdict")
    done < <(list_jobs)
    section "Stuck-job detector (threshold ${STUCK_SECONDS}s, config/settings.conf)"
    table_print "Job|Queue|User|State|Proc age|Verdict" "${rows[@]}"
    if ((found)); then
        msg_warn "Problems found. Fix with: cancel ID, -C ID (resume) or module 1 -> recover printer"
        log_msg WARN "stuck/blocked jobs detected"
    else
        msg_ok "No stuck jobs"
    fi
}

# -----------------------------------------------------------------------------
# flock demo: 5 parallel workers add 1 to a counter 40 times each.
#   without a lock: read-modify-write races lose updates  (< 200)
#   with flock    : the critical section is mutually exclusive (= 200)
# -----------------------------------------------------------------------------
flock_demo() {
    local f="$DATA_DIR/counter.demo" lockf="$LOCK_DIR/counter.lock" i v
    section "Race condition demo: 5 processes x 40 increments of one shared file"
    worker_nolock() { for ((i = 0; i < 40; i++)); do v=$(<"$f"); echo $((v + 1)) >"$f"; done; }
    worker_lock() {
        for ((i = 0; i < 40; i++)); do
            { flock 9; v=$(<"$f"); echo $((v + 1)) >"$f"; } 9>"$lockf"
        done
    }
    echo 0 >"$f"
    for _ in 1 2 3 4 5; do worker_nolock & done; wait
    local r1; r1=$(<"$f")
    echo 0 >"$f"
    for _ in 1 2 3 4 5; do worker_lock & done; wait
    local r2; r2=$(<"$f")
    rm -f "$f"
    table_print "Run|Expected|Got|Result" \
        "Without lock|200|$r1|$( ((r1 == 200)) && echo "${C_YELLOW}${DOT} no race this time (run again)${C_RESET}" || echo "${C_RED}${DOT} $((200 - r1)) updates LOST${C_RESET}")" \
        "With flock|200|$r2|$( ((r2 == 200)) && echo "${C_GREEN}${DOT} correct${C_RESET}" || echo "${C_RED}${DOT} wrong${C_RESET}")"
    msg_info "The toolkit uses the same flock pattern for history, quota and log files (lib/common.sh)."
    if command -v lslocks >/dev/null 2>&1; then
        section "Locks held right now (lslocks)"
        lslocks -o COMMAND,PID,TYPE,PATH 2>/dev/null | { grep -E "COMMAND|$PS_HOME" || echo "   (none at this moment)"; }
    fi
}

system_summary() {
    local load mem
    load=$(cut -d' ' -f1-3 /proc/loadavg)
    mem=$(free -m | awk '/^Mem:/{printf "%d/%d MB used", $3, $2}')
    msg_info "Load average: $load   Memory: $mem   cupsd PID: $(cupsd_pid || echo none)"
}

menu() {
    local c a
    while true; do
        clear_screen
        banner "MODULE 3 - PROCESS MANAGEMENT" "cupsd -> filters -> backend   |   signals   |   flock"
        system_summary
        show_processes || true
        cat <<EOF

  1) Refresh          2) Processes of a job     3) Suspend PID (SIGSTOP)
  4) Resume PID       5) Kill PID (TERM->KILL)  6) Suspend whole job
  7) Resume whole job 8) Detect stuck jobs      9) flock race-condition demo
  0) Back
EOF
        ask c "Choose"
        case "$c" in
            1|"") continue ;;
            2) ask a "Job id"; show_processes "$a" || true ;;
            3) ask a "PID"; send_signal "$a" STOP || true ;;
            4) ask a "PID"; send_signal "$a" CONT || true ;;
            5) ask a "PID"; confirm "Kill process $a?" && { kill_process "$a" || true; } ;;
            6) ask a "Job id"; signal_job "$a" STOP || true ;;
            7) ask a "Job id"; signal_job "$a" CONT || true ;;
            8) detect_stuck || true ;;
            9) flock_demo ;;
            0|q) return 0 ;;
            *) msg_err "Invalid choice" ;;
        esac
        pause
    done
}

main() {
    require_cups
    (($# == 0)) && { [[ $EUID -eq 0 ]] || msg_warn "Run with sudo to signal CUPS processes"; menu; return; }
    local rc=0
    while getopts ":lj:s:c:k:S:C:dxh" opt; do
        case "$opt" in
            l) system_summary; show_processes ;;
            j) show_processes "$OPTARG" ;;
            s) send_signal "$OPTARG" STOP || rc=1 ;;
            c) send_signal "$OPTARG" CONT || rc=1 ;;
            k) kill_process "$OPTARG" || rc=1 ;;
            S) signal_job "$OPTARG" STOP || rc=1 ;;
            C) signal_job "$OPTARG" CONT || rc=1 ;;
            d) detect_stuck ;;
            x) flock_demo ;;
            h) sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//' ;;
            :) die "Option -$OPTARG needs a value" ;;
            \?) die "Unknown option -$OPTARG (use -h)" ;;
        esac
    done
    return "$rc"
}
if [[ "${PRINTOS_PROCESS_LIBRARY_ONLY:-0}" != 1 ]]; then
    main "$@"
fi
