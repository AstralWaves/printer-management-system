#!/bin/bash
# =============================================================================
#  modules/dashboard.sh  -  live status screen
#
#  Printer states, queue lengths, active jobs, quota bars, jobs-per-user chart
#  and the latest audit events. Refreshes every DASH_REFRESH seconds.
#
#  Usage:  dashboard.sh            live loop (press q to quit)
#          dashboard.sh -1         draw once (for scripts or: watch -c -n 3 dashboard.sh -1)
#          dashboard.sh -i SEC     custom refresh interval
# =============================================================================
set -euo pipefail
export PS_MODULE="dashboard"
# shellcheck source=../lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/common.sh"
# shellcheck source=../lib/quota.sh
source "$PS_ROOT/lib/quota.sh"
ensure_dirs

draw() {
    local -a rows=()
    local p state acc q active up
    up=$(cups_running && echo "${C_GREEN}running${C_RESET}" || echo "${C_RED}DOWN${C_RESET}")
    banner "PRINT SERVER DASHBOARD" "$(hostname)  |  $(now_ts)  |  refresh ${DASH_REFRESH}s  |  q = quit"
    printf '  cupsd: %s   default: %s   load: %s\n' "$up" "$(lpstat -d 2>/dev/null | awk '{print $NF}')" "$(cut -d' ' -f1-3 /proc/loadavg)"

    # ---- printers -----------------------------------------------------------
    local jobs_all
    jobs_all=$(list_jobs)
    while read -r p; do
        state=$(printer_state "$p"); acc=$(printer_accepting "$p")
        q=$(awk -F'|' -v d="$p" '$2==d' <<<"$jobs_all" | grep -c . || true)
        active=$(lpstat -p "$p" 2>/dev/null | grep -oE 'now printing [^ ]+' | awk '{print $3}' | sed 's/\.$//' || true)
        [[ "$acc" == yes ]] && acc="${C_GREEN}yes${C_RESET}" || acc="${C_RED}no${C_RESET}"
        rows+=("$p|$(status_dot "$state")|$acc|$q $(ascii_bar "$q" 10 10)|${active:--}")
    done < <(list_destinations)
    section "Printers"
    table_print "Destination|State|Accepting|Queue|Printing now" "${rows[@]}"

    # ---- active jobs --------------------------------------------------------
    rows=()
    local id dest user st prio msg
    while IFS="|" read -r id dest user _ st prio msg; do
        [[ -z "$id" ]] && continue
        rows+=("$id|$dest|$user|$(status_dot "$st")|$prio|${msg:0:28}")
    done < <(head -n 8 <<<"$jobs_all")
    section "Active jobs ($(grep -c . <<<"$jobs_all" || true) total, first 8)"
    table_print "Job|Queue|User|State|Prio|Status" "${rows[@]}"

    # ---- quota bars + jobs per user -------------------------------------------
    rows=()
    local used limit max
    max=$(awk -F'|' '{print $2}' "$QUOTA_DB" 2>/dev/null | sort -rn | head -n1)
    while IFS='|' read -r user _; do
        [[ -z "$user" ]] && continue
        used=$(quota_used "$user"); limit=$(quota_limit "$user")
        if ((limit == 0)); then
            rows+=("$user|$(get_role "$user")|$used / ∞|$(ascii_bar "$used" "${max:-1}" 20) ${C_DIM}unlimited${C_RESET}")
        else
            rows+=("$user|$(get_role "$user")|$used / $limit|$(ascii_bar "$used" "$limit" 20) $((used * 100 / limit))%")
        fi
    done < <(sort -t'|' -k2 -rn "$QUOTA_DB" 2>/dev/null | head -n 6)
    section "Quota usage (top 6)"
    table_print "User|Role|Pages|Usage" "${rows[@]}"

    section "Jobs per user (history)"
    local n jmax=0
    while read -r n user; do
        ((jmax == 0)) && jmax=$n
        printf '  %-10s %s %s\n' "$user" "$(ascii_bar "$n" "$jmax" 30)" "$n"
    done < <(awk -F'|' 'NF>=3{c[$3]++} END{for (u in c) print c[u], u}' "$HISTORY_DB" 2>/dev/null | sort -rn | head -n 5)

    section "Latest events"
    tail -n 4 "$AUDIT_LOG" 2>/dev/null | awk -F'|' '{printf "  %s  %-8s %-10s %s\n", $1, $2, $4, substr($5,1,40)}' || true
}

main() {
    local once=0
    while getopts ":1i:h" opt; do
        case "$opt" in
            1) once=1 ;;
            i) is_pos_int "$OPTARG" || die "Interval must be > 0"; DASH_REFRESH=$OPTARG ;;
            h) sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; return 0 ;;
            *) die "Bad option (use -h)" ;;
        esac
    done
    require_cmd lpstat
    if ((once)) || [[ ! -t 1 ]]; then draw; return 0; fi
    tput civis 2>/dev/null || true
    trap 'tput cnorm 2>/dev/null; echo' EXIT
    trap 'exit 0' INT TERM
    local key frame
    clear_screen
    while true; do
        frame=$(draw)                  # render off-screen first = no flicker
        tput cup 0 0 2>/dev/null || clear
        printf '%s\n' "$frame"
        tput ed 2>/dev/null || true
        if read -r -s -n1 -t "$DASH_REFRESH" key; then
            [[ "$key" == [qQ] ]] && break
        fi
    done
}
main "$@"
