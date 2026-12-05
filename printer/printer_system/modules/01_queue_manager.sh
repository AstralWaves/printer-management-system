#!/bin/bash
# =============================================================================
#  modules/01_queue_manager.sh  -  MODULE 1: Smart Print Queue Management
#
#  Jobs    : add (via module 2 validation), cancel, hold, release,
#            re-prioritize (lp -i ID -q N), move between queues (lpmove)
#  Printers: pause/resume (cupsdisable/cupsenable), reject/accept
#  Errors  : simulate paper jam / offline / out of paper / bad device,
#            then recover
#
#  CLI usage (used by tests/demo.sh):
#    01_queue_manager.sh -l                 list printers + jobs
#    01_queue_manager.sh -c ID              cancel job      -C DEST  cancel all on DEST
#    01_queue_manager.sh -H ID              hold job        -R ID    release job
#    01_queue_manager.sh -q ID:PRIO         set priority (1-100)
#    01_queue_manager.sh -m ID:DEST         move job        -M SRC:DST move all jobs
#    01_queue_manager.sh -p DEST            pause printer   -r DEST  resume printer
#    01_queue_manager.sh -e DEST:TYPE       simulate error (jam|offline|paper|device)
#    01_queue_manager.sh -f DEST            recover printer from simulated error
#    (no option)                            interactive menu
# =============================================================================
set -euo pipefail
export PS_MODULE="queue"
# shellcheck source=../lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/common.sh"
ensure_dirs

# -----------------------------------------------------------------------------
# Views
# -----------------------------------------------------------------------------
show_printers() {
    local -a rows=()
    local p state acc queued msg
    while read -r p; do
        state=$(printer_state "$p"); acc=$(printer_accepting "$p")
        queued=$(list_jobs "$p" | wc -l)
        msg=$(printer_message "$p" | cut -c1-38)
        [[ "$acc" == yes ]] && acc="${C_GREEN}yes${C_RESET}" || acc="${C_RED}no${C_RESET}"
        rows+=("$p|$(status_dot "$state")|$acc|$queued|${msg//|//}")
    done < <(list_destinations)
    section "Printers and classes"
    table_print "Destination|State|Accepting|Jobs|Message" "${rows[@]}"
}

show_jobs() {
    local -a rows=()
    local id dest user size state prio status
    while IFS='|' read -r id dest user size state prio status; do
        rows+=("$id|$dest|$user|$((size / 1024)) KB|$(status_dot "$state")|$prio|${status:0:30}")
    done < <(list_jobs)
    section "Active queue (not completed) - CUPS orders by priority, then age"
    table_print "Job|Queue|User|Size|State|Prio|Status" "${rows[@]}"
}

# -----------------------------------------------------------------------------
# Job operations (each validates its input first)
# -----------------------------------------------------------------------------
need_job() {
    is_pos_int "$1" || { msg_err "Job id must be a positive number"; return 1; }
    job_exists "$1" || { msg_err "Job $1 is not in any active queue"; return 1; }
}
need_dest() {
    printer_exists "$1" || { msg_err "Unknown printer/class '$1'"; return 1; }
}

cancel_job() {
    need_job "$1" || return 1
    cancel "$1" && msg_ok "Job $1 cancelled" && audit "CANCEL" "job=$1"
}
cancel_all() {
    need_dest "$1" || return 1
    cancel -a "$1" && msg_ok "All jobs on $1 cancelled" && audit "CANCEL_ALL" "dest=$1"
}
hold_job() {
    need_job "$1" || return 1
    [[ "$(job_state "$1")" == processing ]] && { msg_err "Job $1 is already printing - cannot hold"; return 1; }
    lp -i "$1" -H hold && msg_ok "Job $1 is on hold" && audit "HOLD" "job=$1"
}
release_job() {
    need_job "$1" || return 1
    [[ "$(job_state "$1")" == held ]] || { msg_warn "Job $1 is not held"; return 1; }
    lp -i "$1" -H resume && msg_ok "Job $1 released" && audit "RELEASE" "job=$1"
}
set_priority() {
    need_job "$1" || return 1
    in_range "$2" 1 100 || { msg_err "Priority must be 1-100 (100 = most urgent)"; return 1; }
    lp -i "$1" -q "$2" && msg_ok "Job $1 priority -> $2" && audit "PRIORITY" "job=$1 prio=$2"
}
move_job() {
    need_job "$1" || return 1
    need_dest "$2" || return 1
    lpmove "$1" "$2" && msg_ok "Job $1 moved to $2" && audit "MOVE" "job=$1 to=$2"
}
move_all() {
    need_dest "$1" || return 1
    need_dest "$2" || return 1
    lpmove "$1" "$2" && msg_ok "All jobs moved $1 -> $2" && audit "MOVE_ALL" "from=$1 to=$2"
}

# -----------------------------------------------------------------------------
# Printer operations
# -----------------------------------------------------------------------------
pause_printer() {
    need_dest "$1" || return 1
    cupsdisable -r "${2:-Paused by $(acting_user) via printer-suite}" "$1"
    msg_ok "$1 paused - new jobs still queue but nothing prints"; audit "PAUSE" "dest=$1"
}
resume_printer() {
    need_dest "$1" || return 1
    cupsenable "$1" && msg_ok "$1 resumed"; audit "RESUME" "dest=$1"
}
reject_jobs() {
    need_dest "$1" || return 1
    cupsreject -r "${2:-Not accepting jobs (admin)}" "$1" && msg_ok "$1 now rejects new jobs"; audit "REJECT" "dest=$1"
}
accept_jobs() {
    need_dest "$1" || return 1
    cupsaccept "$1" && msg_ok "$1 accepts jobs again"; audit "ACCEPT" "dest=$1"
}

# -----------------------------------------------------------------------------
# Error simulation. The original device URI is saved so "recover" can undo it.
# -----------------------------------------------------------------------------
simulate_error() {
    local dest=$1 type=$2 uri tmp out
    need_dest "$dest" || return 1
    case "$type" in
        jam)
            uri=$(lpstat -v "$dest" 2>/dev/null | awk '{print $NF}')
            if [[ "$uri" != slowfile:* ]]; then
                msg_err "Paper-jam simulation needs a slowfile printer (Lab-Color or Library-BW)"; return 1
            fi
            # The backend sees "JAM" in the title, reports a jam and exits with
            # CUPS_BACKEND_STOP -> CUPS itself stops the queue (real error path).
            tmp=$(mktemp /tmp/jam-XXXX.txt); echo "paper jam test" >"$tmp"
            out=$(lp -d "$dest" -q 100 -t "JAM-test" "$tmp")   # priority 100 = next in line
            rm -f "$tmp"
            parse_job_id "$out" >>"$DATA_DIR/jam_job.$dest"   # recover cancels it
            msg_info "Sent a 'JAM' job - waiting for the backend to report the error..."
            for _ in {1..45}; do [[ "$(printer_state "$dest")" == disabled ]] && break; sleep 1; done
            [[ "$(printer_state "$dest")" == disabled ]] \
                || msg_info "Printer is still busy - it will jam as soon as the JAM job starts" ;;
        offline)
            cupsdisable -r "Printer offline (simulated)" "$dest"
            cupsreject -r "Printer offline (simulated)" "$dest" ;;
        paper)
            cupsdisable -r "Out of paper - load tray 1 (simulated)" "$dest" ;;
        device)
            uri=$(lpstat -v "$dest" 2>/dev/null | awk '{print $NF}')
            [[ -f "$DATA_DIR/uri_backup.$dest" ]] || echo "$uri" >"$DATA_DIR/uri_backup.$dest"
            # A device URI that cannot work: the next job fails and, because of
            # "ErrorPolicy stop-printer", CUPS stops the queue.
            lpadmin -p "$dest" -v "slowfile:/proc/printer-not-found" ;;
        *) msg_err "Unknown error type '$type' (jam|offline|paper|device)"; return 1 ;;
    esac
    msg_warn "$dest: simulated '$type' error"
    lpstat -p "$dest" | sed "s/^/   /"
    audit "SIM_ERROR" "dest=$dest type=$type"
}

recover_printer() {
    local dest=$1
    need_dest "$dest" || return 1
    if [[ -f "$DATA_DIR/uri_backup.$dest" ]]; then
        lpadmin -p "$dest" -v "$(cat "$DATA_DIR/uri_backup.$dest")"
        rm -f "$DATA_DIR/uri_backup.$dest"
        msg_ok "Device URI restored"
    fi
    # The JAM test job would jam again after enabling, so cancel it first.
    if [[ -f "$DATA_DIR/jam_job.$dest" ]]; then
        while read -r j; do cancel "$j" 2>/dev/null || true; done <"$DATA_DIR/jam_job.$dest"
        rm -f "$DATA_DIR/jam_job.$dest"
        msg_ok "Removed the jammed test job"
    fi
    cupsenable "$dest"; cupsaccept "$dest"
    msg_ok "$dest recovered: $(status_dot "$(printer_state "$dest")")"
    audit "RECOVER" "dest=$dest"
}

# -----------------------------------------------------------------------------
# Interactive menu
# -----------------------------------------------------------------------------
menu() {
    local c a b t
    while true; do
        clear_screen
        banner "MODULE 1 - SMART PRINT QUEUE MANAGEMENT" "lp | lpstat | cancel | lpmove | cupsenable/disable"
        show_printers
        show_jobs
        cat <<EOF

  Jobs:     1) Add job   2) Cancel job   3) Cancel ALL on queue   4) Hold
            5) Release   6) Priority     7) Move job              8) Move ALL
  Printers: 9) Pause    10) Resume      11) Reject new jobs      12) Accept
  Errors:  13) Simulate error           14) Recover printer
            r) Refresh   0) Back
EOF
        ask c "Choose"
        case "$c" in
            1) ask a "File path"; ask b "Printer/class" "$DEFAULT_PRINTER"; ask t "Priority 1-100" 50
               "$MODULE_DIR/02_file_history.sh" -s "$a" -d "$b" -q "$t" || true ;;
            2) ask a "Job id"; cancel_job "$a" || true ;;
            3) ask a "Queue"; confirm "Cancel every job on $a?" && { cancel_all "$a" || true; } ;;
            4) ask a "Job id"; hold_job "$a" || true ;;
            5) ask a "Job id"; release_job "$a" || true ;;
            6) ask a "Job id"; ask b "New priority 1-100"; set_priority "$a" "$b" || true ;;
            7) ask a "Job id"; ask b "Target printer/class"; move_job "$a" "$b" || true ;;
            8) ask a "From queue"; ask b "To queue"; move_all "$a" "$b" || true ;;
            9) ask a "Printer"; pause_printer "$a" || true ;;
            10) ask a "Printer"; resume_printer "$a" || true ;;
            11) ask a "Printer"; reject_jobs "$a" || true ;;
            12) ask a "Printer"; accept_jobs "$a" || true ;;
            13) ask a "Printer" "Lab-Color"; ask b "Error type (jam|offline|paper|device)" "jam"
                simulate_error "$a" "$b" || true ;;
            14) ask a "Printer" "Lab-Color"; recover_printer "$a" || true ;;
            r|R|"") continue ;;
            0|q) return 0 ;;
            *) msg_err "Invalid choice" ;;
        esac
        pause
    done
}

split_pair() {  # split_pair "A:B" -> sets PAIR_A and PAIR_B
    [[ "$1" == *:* ]] || die "Expected VALUE:VALUE, got '$1'"
    PAIR_A=${1%%:*}; PAIR_B=${1#*:}
}

main() {
    require_cups
    (($# == 0)) && { menu; return; }
    local rc=0
    while getopts ":lc:C:H:R:q:m:M:p:r:e:f:h" opt; do
        case "$opt" in
            l) show_printers; show_jobs ;;
            c) cancel_job "$OPTARG" || rc=1 ;;
            C) cancel_all "$OPTARG" || rc=1 ;;
            H) hold_job "$OPTARG" || rc=1 ;;
            R) release_job "$OPTARG" || rc=1 ;;
            q) split_pair "$OPTARG"; set_priority "$PAIR_A" "$PAIR_B" || rc=1 ;;
            m) split_pair "$OPTARG"; move_job "$PAIR_A" "$PAIR_B" || rc=1 ;;
            M) split_pair "$OPTARG"; move_all "$PAIR_A" "$PAIR_B" || rc=1 ;;
            p) pause_printer "$OPTARG" || rc=1 ;;
            r) resume_printer "$OPTARG" || rc=1 ;;
            e) split_pair "$OPTARG"; simulate_error "$PAIR_A" "$PAIR_B" || rc=1 ;;
            f) recover_printer "$OPTARG" || rc=1 ;;
            h) sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//' ;;
            :) die "Option -$OPTARG needs a value" ;;
            \?) die "Unknown option -$OPTARG (use -h)" ;;
        esac
    done
    return "$rc"
}
main "$@"
