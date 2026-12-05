#!/bin/bash
set -euo pipefail

export PS_MODULE="api"
SCRIPT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../lib/common.sh
source "$SCRIPT_ROOT/lib/common.sh"
# shellcheck source=../lib/quota.sh
source "$PS_ROOT/lib/quota.sh"

require_root
ensure_dirs

json_string() {
    local value=$1
    value=${value//\\/\\\\}
    value=${value//\"/\\\"}
    value=${value//$'\n'/\\n}
    value=${value//$'\r'/\\r}
    value=${value//$'\t'/\\t}
    printf '"%s"' "$value"
}

valid_user() { [[ "$1" =~ ^[A-Za-z_][A-Za-z0-9_.-]{0,63}$ ]]; }
valid_dest() { is_safe_name "$1"; }
valid_title() {
    [[ -n "$1" && ${#1} -le 128 && "$1" != *"|"* && "$1" != *$'\n'* && "$1" != *$'\r'* ]]
}

print_printers() {
    local name state accepting message count is_class first=1
    printf '['
    while IFS= read -r name; do
        [[ -n "$name" ]] || continue
        state=$(printer_state "$name")
        accepting=$(printer_accepting "$name")
        message=$(printer_message "$name")
        count=$(list_jobs "$name" | grep -c . || true)
        is_class=0
        list_classes | grep -Fxq -- "$name" && is_class=1
        ((first)) || printf ','
        first=0
        printf '{"name":%s,"state":%s,"accepting_jobs":%s,"queue_length":%s,"message":%s,"is_class":%s}' \
            "$(json_string "$name")" "$(json_string "$state")" \
            "$([[ "$accepting" == yes ]] && echo true || echo false)" \
            "$count" "$(json_string "$message")" "$([[ "$is_class" == 1 ]] && echo true || echo false)"
    done < <(list_destinations)
    printf ']\n'
}

print_jobs() {
    local id dest user size state priority message first=1
    printf '['
    while IFS='|' read -r id dest user size state priority message; do
        [[ -n "$id" ]] || continue
        ((first)) || printf ','
        first=0
        printf '{"id":%s,"printer":%s,"username":%s,"file_size":%s,"status":%s,"priority":%s,"message":%s}' \
            "$(json_string "$id")" "$(json_string "$dest")" "$(json_string "$user")" \
            "${size:-0}" "$(json_string "$state")" \
            "$([[ "$priority" =~ ^[0-9]+$ ]] && echo "$priority" || echo null)" \
            "$(json_string "$message")"
    done < <(list_jobs)
    printf ']\n'
}

print_history() {
    local id submitted username printer title pages copies archived status priority first=1
    "$MODULE_DIR/02_file_history.sh" -y >/dev/null
    printf '['
    while IFS='|' read -r id submitted username printer title pages copies archived status priority; do
        [[ -n "$id" ]] || continue
        ((first)) || printf ','
        first=0
        printf '{"id":%s,"submitted_at":%s,"username":%s,"printer":%s,"title":%s,"pages":%s,"copies":%s,"status":%s,"priority":%s}' \
            "$(json_string "$id")" "$(json_string "$submitted")" \
            "$(json_string "$username")" "$(json_string "$printer")" \
            "$(json_string "$title")" "${pages:-0}" "${copies:-0}" \
            "$(json_string "$status")" "${priority:-50}"
    done <"$HISTORY_DB"
    printf ']\n'
}

print_quotas() {
    local username role used limit first=1
    printf '['
    while IFS= read -r username; do
        [[ -n "$username" ]] || continue
        role=$(get_role "$username")
        used=$(quota_used "$username")
        limit=$(quota_limit "$username")
        ((first)) || printf ','
        first=0
        printf '{"username":%s,"role":%s,"used_pages":%s,"limit_pages":%s}' \
            "$(json_string "$username")" "$(json_string "$role")" \
            "${used:-0}" "${limit:-0}"
    done < <({ cut -d'|' -f1 "$ROLES_DB"; cut -d'|' -f1 "$QUOTA_DB"; } | sort -u)
    printf ']\n'
}

print_activity() {
    local timestamp username module action details first=1
    printf '['
    while IFS='|' read -r timestamp username module action details; do
        [[ -n "$timestamp" ]] || continue
        ((first)) || printf ','
        first=0
        printf '{"timestamp":%s,"username":%s,"module":%s,"action":%s,"details":%s}' \
            "$(json_string "$timestamp")" "$(json_string "$username")" \
            "$(json_string "$module")" "$(json_string "$action")" \
            "$(json_string "$details")"
    done < <(tail -n 100 "$AUDIT_LOG" 2>/dev/null || true)
    printf ']\n'
}

print_processes() {
    export PRINTOS_PROCESS_LIBRARY_ONLY=1
    # shellcheck source=03_process_manager.sh
    source "$MODULE_DIR/03_process_manager.sh"
    collect_processes
    local row pid ppid username cpu memory rss elapsed state role job command first=1
    printf '['
    for row in "${PROC_ROWS[@]}"; do
        IFS='|' read -r pid ppid username cpu memory rss elapsed state role job command <<<"$row"
        ((first)) || printf ','
        first=0
        printf '{"pid":%s,"ppid":%s,"username":%s,"cpu_percent":%s,"memory_percent":%s,"rss_kb":%s,"elapsed_seconds":%s,"state":%s,"role":%s,"job_id":%s,"command":%s}' \
            "$pid" "$ppid" "$(json_string "$username")" \
            "${cpu:-0}" "${memory:-0}" "${rss:-0}" "${elapsed:-0}" \
            "$(json_string "$state")" "$(json_string "$role")" \
            "$(json_string "$job")" "$(json_string "$command")"
    done
    printf ']\n'
}

print_schedule() {
    local algorithm=$1 quantum=$2 spec=$3
    [[ "$algorithm" =~ ^(fcfs|sjf|srtf|prio|rr)$ ]] || die "Unsupported algorithm"
    is_pos_int "$quantum" || die "Time quantum must be a positive integer"
    export PRINTOS_SCHEDULER_LIBRARY_ONLY=1
    # shellcheck source=04_scheduler_sim.sh
    source "$MODULE_DIR/04_scheduler_sim.sh"
    QUANTUM=$quantum
    load_manual "$spec"
    run_algo "$algorithm"
    compute_metrics

    local first=1 i
    printf '{"algorithm":%s,"time_quantum":%s,"average_waiting_time":%s,"average_turnaround_time":%s,"average_response_time":%s,"context_switches":%s,"processes":[' \
        "$(json_string "$algorithm")" "$QUANTUM" "$AVG_WT" "$AVG_TAT" "$AVG_RT" "$SWITCHES"
    for ((i = 0; i < ${#NAME[@]}; i++)); do
        ((first)) || printf ','
        first=0
        printf '{"name":%s,"arrival_time":%s,"burst_time":%s,"priority":%s,"start_time":%s,"completion_time":%s,"turnaround_time":%s,"waiting_time":%s,"response_time":%s}' \
            "$(json_string "${NAME[i]}")" "${AT[i]}" "${BT[i]}" "${PR[i]}" \
            "${ST[i]}" "${CT[i]}" "$((CT[i] - AT[i]))" \
            "$((CT[i] - AT[i] - BT[i]))" "$((ST[i] - AT[i]))"
    done
    first=1
    printf '],"gantt":['
    for ((i = 0; i < ${#G_NAME[@]}; i++)); do
        ((first)) || printf ','
        first=0
        printf '{"process":%s,"start":%s,"end":%s}' \
            "$(json_string "${G_NAME[i]}")" "${G_START[i]}" "${G_END[i]}"
    done
    printf ']}\n'
}

submit_job() {
    local file=$1 dest=$2 username=$3 copies=$4 priority=$5 title=$6 real_file output id
    valid_user "$username" || die "Invalid user name"
    valid_dest "$dest" || die "Invalid printer name"
    is_pos_int "$copies" && ((copies <= 99)) || die "Copies must be between 1 and 99"
    in_range "$priority" 1 100 || die "Priority must be between 1 and 100"
    valid_title "$title" || die "Title must be 1-128 printable characters and cannot contain pipes"

    real_file=$(realpath -e -- "$file") || die "Upload file is missing"
    case "$real_file" in
        "$DATA_DIR"/api-uploads/*) ;;
        *) die "Upload path is outside the API staging directory" ;;
    esac
    [[ -f "$real_file" ]] || die "Upload must be a regular file"
    printer_exists "$dest" || die "Unknown printer '$dest'"
    output=$(SUDO_USER="$username" bash "$MODULE_DIR/02_file_history.sh" -s "$real_file" -d "$dest" \
        -u "$username" -n "$copies" -q "$priority" -t "$title" 2>&1) \
        || { printf '%s\n' "$output" >&2; return 1; }
    id=$(grep -oE -- '-[0-9]+ \(' <<<"$output" | tail -n1 | tr -dc '0-9')
    [[ -n "$id" ]] || { printf '%s\n' "CUPS accepted the submission but no job id was returned." >&2; return 1; }
    printf '{"id":%s,"message":%s}\n' "$(json_string "$id")" "$(json_string "$output")"
}

cancel_job() {
    local id=$1 username=$2 owner
    is_pos_int "$id" || die "Job id must be a positive integer"
    valid_user "$username" || die "Invalid user name"
    owner=$(job_field "$id" 3)
    [[ -n "$owner" ]] || die "Job is not in an active CUPS queue"
    [[ "$owner" == "$username" || "$(get_role "$username")" == admin ]] \
        || die "You may only cancel your own jobs"
    SUDO_USER="$username" bash "$MODULE_DIR/01_queue_manager.sh" -c "$id" >/dev/null
    printf '{"id":%s,"cancelled":true}\n' "$(json_string "$id")"
}

queue_action() {
    local action=$1 id=$2 username=$3 value=${4:-} owner state role
    is_pos_int "$id" || die "Job id must be a positive integer"
    valid_user "$username" || die "Invalid user name"
    owner=$(job_field "$id" 3)
    [[ -n "$owner" ]] || die "Job is not in an active CUPS queue"
    role=$(get_role "$username")
    [[ "$owner" == "$username" || "$role" == admin ]] \
        || die "You may only manage your own jobs"
    state=$(job_state "$id")
    case "$action" in
        hold)
            [[ "$state" != processing ]] || die "A job that is printing cannot be held"
            SUDO_USER="$username" bash "$MODULE_DIR/01_queue_manager.sh" -H "$id" >/dev/null
            ;;
        release)
            [[ "$state" == held ]] || die "Job is not held"
            SUDO_USER="$username" bash "$MODULE_DIR/01_queue_manager.sh" -R "$id" >/dev/null
            ;;
        priority)
            in_range "$value" 1 100 || die "Priority must be between 1 and 100"
            SUDO_USER="$username" bash "$MODULE_DIR/01_queue_manager.sh" -q "$id:$value" >/dev/null
            ;;
        move)
            [[ "$role" == admin ]] || die "Administrator role required to move jobs"
            valid_dest "$value" && printer_exists "$value" || die "Unknown destination"
            SUDO_USER="$username" bash "$MODULE_DIR/01_queue_manager.sh" -m "$id:$value" >/dev/null
            ;;
        *) die "Unknown queue action" ;;
    esac
    printf '{"id":%s,"action":%s,"value":%s}\n' \
        "$(json_string "$id")" "$(json_string "$action")" "$(json_string "$value")"
}

printer_action() {
    local action=$1 destination=$2 username=$3
    valid_dest "$destination" && printer_exists "$destination" || die "Unknown destination"
    valid_user "$username" && [[ "$(get_role "$username")" == admin ]] \
        || die "Administrator role required"
    case "$action" in
        pause) SUDO_USER="$username" bash "$MODULE_DIR/01_queue_manager.sh" -p "$destination" >/dev/null ;;
        resume) SUDO_USER="$username" bash "$MODULE_DIR/01_queue_manager.sh" -r "$destination" >/dev/null ;;
        *) die "Unknown printer action" ;;
    esac
    printf '{"printer":%s,"action":%s}\n' \
        "$(json_string "$destination")" "$(json_string "$action")"
}

process_action() {
    local pid=$1 action=$2 username=$3 option
    is_pos_int "$pid" || die "PID must be a positive integer"
    valid_user "$username" && [[ "$(get_role "$username")" == admin ]] \
        || die "Administrator role required"
    case "$action" in
        stop) option=-s ;;
        resume) option=-c ;;
        terminate) option=-k ;;
        *) die "Unknown process action" ;;
    esac
    SUDO_USER="$username" bash "$MODULE_DIR/03_process_manager.sh" "$option" "$pid" >/dev/null
    printf '{"pid":%s,"action":%s}\n' "$pid" "$(json_string "$action")"
}

main() {
    local action=${1:-}
    shift || true
    case "$action" in
        printers) (($# == 0)) || die "Unexpected arguments"; require_cups; print_printers ;;
        jobs) (($# == 0)) || die "Unexpected arguments"; require_cups; print_jobs ;;
        history) (($# == 0)) || die "Unexpected arguments"; print_history ;;
        quotas) (($# == 0)) || die "Unexpected arguments"; require_cups; print_quotas ;;
        activity) (($# == 0)) || die "Unexpected arguments"; require_cups; print_activity ;;
        processes) (($# == 0)) || die "Unexpected arguments"; require_cups; print_processes ;;
        schedule) (($# == 3)) || die "Expected algorithm quantum workload"; print_schedule "$1" "$2" "$3" ;;
        account-exists)
            (($# == 1)) && valid_user "$1" || die "Invalid user name"
            user_exists "$1" && printf '{"exists":true}\n' || printf '{"exists":false}\n'
            ;;
        user-role)
            (($# == 1)) && valid_user "$1" || die "Invalid user name"
            user_exists "$1" || die "No Linux user '$1'"
            printf '{"username":%s,"role":%s}\n' \
                "$(json_string "$1")" "$(json_string "$(get_role "$1")")"
            ;;
        set-role)
            (($# == 2 || $# == 3)) && valid_user "$1" && [[ "$2" =~ ^(admin|staff|guest)$ ]] \
                || die "Invalid role assignment"
            valid_user "${3:-$(acting_user)}" || die "Invalid acting user"
            SUDO_USER="${3:-$(acting_user)}" bash "$MODULE_DIR/05_access_quota.sh" -u "$1:$2" >/dev/null
            printf '{"username":%s,"role":%s}\n' "$(json_string "$1")" "$(json_string "$2")"
            ;;
        block-user)
            (($# == 1 || $# == 2)) && valid_user "$1" || die "Invalid user name"
            valid_user "${2:-$(acting_user)}" || die "Invalid acting user"
            SUDO_USER="${2:-$(acting_user)}" bash "$MODULE_DIR/05_access_quota.sh" -b "$1" >/dev/null
            printf '{"username":%s,"blocked":true}\n' "$(json_string "$1")"
            ;;
        submit) (($# == 6)) || die "Expected file destination username copies priority title"; submit_job "$@" ;;
        cancel) (($# == 2)) || die "Expected job-id username"; cancel_job "$1" "$2" ;;
        queue-action) (($# >= 3 && $# <= 4)) || die "Expected action job-id username [value]"; queue_action "$@" ;;
        printer-action) (($# == 3)) || die "Expected action destination username"; printer_action "$@" ;;
        process-action) (($# == 3)) || die "Expected PID action username"; process_action "$1" "$2" "$3" ;;
        quota-reset)
            (($# == 2)) && valid_user "$1" && valid_user "$2" || die "Invalid quota reset request"
            [[ "$(get_role "$2")" == admin ]] || die "Administrator role required"
            SUDO_USER="$2" bash "$MODULE_DIR/05_access_quota.sh" -r "$1" >/dev/null
            printf '{"username":%s,"reset":true}\n' "$(json_string "$1")"
            ;;
        *) die "Unknown API bridge operation" ;;
    esac
}

main "$@"
