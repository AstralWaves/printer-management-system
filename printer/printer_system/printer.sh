#!/bin/bash
# =============================================================================
#  printer.sh  -  MAIN MENU of the CUPS Print Server Management Suite
#
#  Usage:  sudo ./printer.sh            interactive menu
#          sudo ./printer.sh -m N       open module N directly (1-5, d = dashboard)
#          ./printer.sh -s              quick status (no root needed)
#          ./printer.sh -h              help
#  After setup it is also installed as:  sudo printer-suite
# =============================================================================
set -euo pipefail
export PS_MODULE="main"
SELF="$(readlink -f "${BASH_SOURCE[0]}")"
# shellcheck source=lib/common.sh
source "$(dirname "$SELF")/lib/common.sh"

declare -A MODULES=(
    [1]="01_queue_manager.sh"
    [2]="02_file_history.sh"
    [3]="03_process_manager.sh"
    [4]="04_scheduler_sim.sh"
    [5]="05_access_quota.sh"
    [d]="dashboard.sh"
)

run_module() {
    local key=$1 file
    file="${MODULE_DIR}/${MODULES[$key]:-}"
    [[ -n "${MODULES[$key]:-}" && -f "$file" ]] || { msg_err "No module '$key'"; return 1; }
    log_msg INFO "open module ${MODULES[$key]}"
    bash "$file" || msg_warn "Module exited with code $?"
}

quick_status() {
    local -a rows=()
    local p
    if ! cups_running; then msg_err "CUPS is not running (sudo systemctl start cups)"; return 1; fi
    while read -r p; do
        rows+=("$p|$(status_dot "$(printer_state "$p")")|$(printer_accepting "$p")|$(list_jobs "$p" | wc -l)")
    done < <(list_destinations)
    table_print "Destination|State|Accepting|Jobs" "${rows[@]}"
}

server_tools() {
    local c
    while true; do
        clear_screen
        banner "SERVER TOOLS (Part A)" "service control | logs | protocols | config check"
        cat <<EOF
  1) Service status (cups, cups-lpd, avahi, smbd)   5) Protocol comparison + tests
  2) Restart CUPS                                   6) Show lpstat -t summary
  3) Tail CUPS error_log                            7) Validate cupsd.conf (cupsd -t)
  4) Tail CUPS access_log                           8) Open web admin URL
  0) Back
EOF
        ask c "Choose"
        case "$c" in
            1) local -a rows=() s
               for s in cups cups-lpd.socket avahi-daemon smbd; do
                   if command -v systemctl >/dev/null && [[ -d /run/systemd/system ]]; then
                       rows+=("$s|$(status_dot "$(systemctl is-active "$s" 2>/dev/null || true)")")
                   else
                       rows+=("$s|$(pgrep -x "${s%%.*}" >/dev/null && status_dot running || status_dot stopped)")
                   fi
               done
               table_print "Service|State" "${rows[@]}" ;;
            2) require_root; { systemctl restart cups 2>/dev/null || service cups restart; } && msg_ok "CUPS restarted"
               audit "RESTART_CUPS" "" ;;
            3) tail -n 25 "$CUPS_LOG_DIR/error_log" 2>/dev/null || msg_err "Cannot read error_log (sudo?)" ;;
            4) tail -n 25 "$CUPS_LOG_DIR/access_log" 2>/dev/null || msg_err "Cannot read access_log (sudo?)" ;;
            5) bash "$PS_ROOT/setup/protocol_test.sh" || true ;;
            6) lpstat -t | head -n 40 ;;
            7) if cupsd -t 2>&1; then msg_ok "cupsd.conf is valid"; fi ;;
            8) msg_info "http://$(hostname -I 2>/dev/null | awk '{print $1}'):631/admin  (or http://localhost:631)" ;;
            0|q) return 0 ;;
            *) msg_err "Invalid choice" ;;
        esac
        pause
    done
}

main_menu() {
    local c
    while true; do
        clear_screen
        banner "CUPS PRINT SERVER MANAGEMENT SUITE" "Operating Systems Project  |  Bash + CUPS  |  $(hostname)"
        quick_status || true
        cat <<EOF

  ${C_BOLD}1)${C_RESET} Smart Print Queue Management       ${C_BOLD}4)${C_RESET} CPU Scheduling Simulator
  ${C_BOLD}2)${C_RESET} File Management & Job History      ${C_BOLD}5)${C_RESET} User Access Control & Quota
  ${C_BOLD}3)${C_RESET} Process Management System          ${C_BOLD}d)${C_RESET} Live Dashboard
  ${C_BOLD}s)${C_RESET} Server tools (Part A)              ${C_BOLD}0)${C_RESET} Exit
EOF
        ask c "Choose"
        case "$c" in
            1|2|3|4|5|d|D) run_module "${c,,}" || true; continue ;;
            s|S) server_tools ;;
            0|q|Q) msg_ok "Bye!"; exit 0 ;;
            "") continue ;;
            *) msg_err "Invalid choice"; sleep 1 ;;
        esac
    done
}

main() {
    local opt
    while getopts ":m:sh" opt; do
        case "$opt" in
            m) require_cups; run_module "$OPTARG"; exit $? ;;
            s) quick_status; exit $? ;;
            h) sed -n '2,10p' "$SELF" | sed 's/^# \{0,1\}//'; exit 0 ;;
            :) die "Option -$OPTARG needs a value" ;;
            \?) die "Unknown option -$OPTARG (use -h)" ;;
        esac
    done
    # Most features need root (lpadmin, signals, logs): re-run through sudo.
    if [[ $EUID -ne 0 ]]; then
        msg_warn "Administrative features need root - restarting with sudo..."
        exec sudo --preserve-env=PS_HOME,NO_COLOR bash "$SELF" "$@"
    fi
    ensure_dirs
    require_cups
    trap 'echo; msg_info "Interrupted"; exit 130' INT
    main_menu
}
main "$@"
