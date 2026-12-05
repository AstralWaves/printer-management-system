#!/bin/bash
# =============================================================================
#  modules/02_file_history.sh  -  MODULE 2: File Management & Job History
#
#  * validates a file (exists, readable, size limit, MIME type) before printing
#  * stages it in spool/, submits it with lp, archives a copy in archive/YYYY-MM/
#  * keeps our own history (data/job_history.db) and syncs states from CUPS
#  * parses the CUPS page_log and access_log into searchable tables
#  * reprints from the archive, auto-cleans old files (also from cron)
#
#  history line:  id|datetime|user|printer|title|pages|copies|archived_file|status|priority
#
#  CLI (non-interactive) usage:
#    02_file_history.sh -v FILE                      validate only
#    02_file_history.sh -s FILE -d DEST [-u USER] [-n COPIES] [-q PRIO] [-t TITLE] [-H]
#    02_file_history.sh -y                           sync statuses from CUPS
#    02_file_history.sh -f "user=alice,printer=Lab-Color,date=2026-11,status=completed"
#    02_file_history.sh -r JOBID                     reprint from archive
#    02_file_history.sh -c                           cleanup (used by cron)
#    02_file_history.sh -P | -A                      page_log | access_log report
#    (no option)                                     interactive menu
# =============================================================================
set -euo pipefail
export PS_MODULE="files"
# shellcheck source=../lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/common.sh"
# shellcheck source=../lib/quota.sh
source "$PS_ROOT/lib/quota.sh"
ensure_dirs

VALIDATION_MSG=""

# -----------------------------------------------------------------------------
# validate_file FILE  -> 0 if OK, else 1 with the reason in VALIDATION_MSG
# -----------------------------------------------------------------------------
validate_file() {
    local f=$1 size max mime ok=0 m
    VALIDATION_MSG=""
    [[ -e "$f" ]] || { VALIDATION_MSG="File does not exist: $f"; return 1; }
    [[ -f "$f" ]] || { VALIDATION_MSG="Not a regular file: $f"; return 1; }
    [[ -r "$f" ]] || { VALIDATION_MSG="File is not readable: $f"; return 1; }
    size=$(stat -c %s "$f")
    ((size > 0)) || { VALIDATION_MSG="File is empty"; return 1; }
    max=$((MAX_FILE_MB * 1024 * 1024))
    ((size <= max)) || { VALIDATION_MSG="File is $((size / 1024 / 1024)) MB - limit is ${MAX_FILE_MB} MB"; return 1; }
    mime=$(file --mime-type -b "$f")
    for m in "${ALLOWED_MIME[@]}"; do [[ "$mime" == "$m" ]] && ok=1; done
    ((ok)) || { VALIDATION_MSG="Type '$mime' not allowed (allowed: ${ALLOWED_MIME[*]})"; return 1; }
    VALIDATION_MSG="OK: $mime, $((size / 1024)) KB, ~$(count_pages "$f") page(s)"
    return 0
}

show_validation() {
    local f=$1
    if validate_file "$f"; then msg_ok "$VALIDATION_MSG"; else msg_err "$VALIDATION_MSG"; return 1; fi
}

# -----------------------------------------------------------------------------
# submit_job FILE DEST USER COPIES PRIORITY TITLE HOLD(0/1)
#   validate -> access check -> quota check -> spool -> lp -> archive -> history
# -----------------------------------------------------------------------------
submit_job() {
    local file=$1 dest=$2 user=$3 copies=$4 prio=$5 title=$6 hold=$7
    local pages total staged out id month archived base
    validate_file "$file" || { msg_err "Validation failed: $VALIDATION_MSG"; return 1; }
    msg_ok "Validation: $VALIDATION_MSG"
    printer_exists "$dest" || { msg_err "Unknown printer/class: $dest"; return 1; }
    [[ "$(printer_accepting "$dest")" == "yes" ]] || { msg_err "$dest is rejecting jobs (cupsreject)"; return 1; }
    is_pos_int "$copies" && ((copies <= 99)) || { msg_err "Copies must be 1-99"; return 1; }
    in_range "$prio" 1 100 || { msg_err "Priority must be 1-100"; return 1; }
    user_exists "$user" || { msg_err "Linux user '$user' does not exist"; return 1; }

    if ! can_use_printer "$user" "$dest"; then
        msg_err "Access denied: role '$(get_role "$user")' may not use $dest"
        audit "DENY" "user=$user printer=$dest reason=role"
        return 1
    fi
    pages=$(count_pages "$file"); total=$((pages * copies))
    if ! quota_check "$user" "$total"; then
        msg_err "Quota exceeded: $user used $(quota_used "$user")/$(quota_limit "$user") pages, job needs $total"
        audit "DENY" "user=$user printer=$dest reason=quota pages=$total"
        return 1
    fi

    # 1) stage the file in spool/ (what we print is a frozen copy)
    base=$(basename -- "$file"); base=${base//[^A-Za-z0-9._-]/_}
    staged="${SPOOL_DIR}/$(date +%Y%m%d-%H%M%S)_${user}_${base}"
    cp -- "$file" "$staged"

    # 2) submit through CUPS
    local -a lp_args=(-d "$dest" -n "$copies" -q "$prio" -t "${title:-$base}")
    ((hold)) && lp_args+=(-H hold)
    [[ "$user" != "$(id -un)" ]] && lp_args+=(-U "$user")   # root may submit for a user
    if ! out=$(lp "${lp_args[@]}" "$staged" 2>&1); then
        msg_err "lp failed: $out"
        rm -f "$staged"
        log_msg ERROR "lp failed for $user on $dest: $out"
        return 1
    fi
    id=$(parse_job_id "$out")

    # 3) archive the staged copy for reprints
    month=$(date +%Y-%m)
    mkdir -p "$ARCHIVE_DIR/$month"
    archived="$ARCHIVE_DIR/$month/${id}_${base}"
    mv -- "$staged" "$archived"

    # 4) record history + quota (both protected by flock)
    append_locked "$HISTORY_DB" "${id}|$(now_ts)|${user}|${dest}|${title:-$base}|${pages}|${copies}|${archived}|$( ((hold)) && echo held || echo submitted)|${prio}"
    quota_add "$user" "$total"
    log_msg INFO "job $id submitted: user=$user dest=$dest pages=$total"
    audit "SUBMIT" "job=$id user=$user printer=$dest pages=$total"
    msg_ok "$out  -> $total page(s) charged to $user"
}

# -----------------------------------------------------------------------------
# sync_history: refresh the status column from CUPS (one IPP call)
# -----------------------------------------------------------------------------
_sync_history() {
    local done_map active tmp
    done_map=$(ipptool -c -d which=completed ipp://localhost/ "$CONFIG_DIR/get-jobs-priority.test" 2>/dev/null \
               | tail -n +2 | awk -F, '{print $1 "=" $3}' | tr '\n' ';' || true)
    active=$(list_jobs | awk -F'|' '{print $1 "=" $5}' | tr '\n' ';')
    tmp=$(mktemp "${HISTORY_DB}.XXXX")
    awk -F'|' -v OFS='|' -v D="$done_map" -v A="$active" '
        BEGIN { n = split(D, d, ";"); for (i = 1; i <= n; i++) { split(d[i], kv, "="); if (kv[1] != "") S[kv[1]] = kv[2] }
                n = split(A, a, ";"); for (i = 1; i <= n; i++) { split(a[i], kv, "="); if (kv[1] != "") S[kv[1]] = kv[2] } }
        { if ($1 in S) $9 = S[$1]; print }' "$HISTORY_DB" >"$tmp"
    mv "$tmp" "$HISTORY_DB"
}
sync_history() {
    if ! command -v ipptool >/dev/null 2>&1; then msg_warn "ipptool missing - cannot sync"; return 0; fi
    with_lock history _sync_history
}

# -----------------------------------------------------------------------------
# search_history "key=value,key=value"  (keys: user printer date status id)
# -----------------------------------------------------------------------------
search_history() {
    local filter=${1:-} u="" p="" d="" s="" j="" kv
    IFS=',' read -r -a kvs <<<"$filter"
    for kv in "${kvs[@]}"; do
        case "${kv%%=*}" in
            user) u=${kv#*=} ;; printer) p=${kv#*=} ;; date) d=${kv#*=} ;;
            status) s=${kv#*=} ;; id) j=${kv#*=} ;; "") ;;
            *) msg_err "Unknown filter '${kv%%=*}' (use user, printer, date, status, id)"; return 1 ;;
        esac
    done
    sync_history
    local -a rows=()
    local id dt user dest title pages copies file status color
    while IFS='|' read -r id dt user dest title pages copies file status _; do
        case "$status" in
            completed) color=$C_GREEN ;; processing|pending|held|submitted|pending-held) color=$C_YELLOW ;; *) color=$C_RED ;;
        esac
        rows+=("$id|$dt|$user|$dest|${title:0:24}|$pages x $copies|${color}${status}${C_RESET}")
    done < <(awk -F'|' -v u="$u" -v p="$p" -v d="$d" -v s="$s" -v j="$j" '
        (u=="" || $3==u) && (p=="" || $4==p) && (d=="" || index($2,d)==1) &&
        (s=="" || $9==s) && (j=="" || $1==j)' "$HISTORY_DB" | tail -n 40)
    section "Job history ${filter:+(filter: $filter)}  - last 40"
    table_print "Job|Submitted|User|Printer|Title|Pages|Status" "${rows[@]}"
    msg_info "Total matching records: $(awk -F'|' -v u="$u" -v p="$p" -v d="$d" -v s="$s" -v j="$j" \
        '(u=="" || $3==u) && (p=="" || $4==p) && (d=="" || index($2,d)==1) && (s=="" || $9==s) && (j=="" || $1==j)' \
        "$HISTORY_DB" | wc -l)"
}

# -----------------------------------------------------------------------------
# reprint JOBID - resubmit the archived copy (quota is charged again)
# -----------------------------------------------------------------------------
reprint() {
    local jid=$1 line user dest title copies file
    is_pos_int "$jid" || { msg_err "Job id must be a number"; return 1; }
    line=$(awk -F'|' -v j="$jid" '$1==j' "$HISTORY_DB" | tail -n1)
    if [[ -z "$line" ]]; then
        msg_warn "Job $jid is not in our history - trying CUPS restart (PreserveJobFiles)"
        lp -i "$jid" -H restart && msg_ok "CUPS restarted job $jid"
        return
    fi
    IFS='|' read -r _ _ user dest title _ copies file _ <<<"$line"
    [[ -f "$file" ]] || { msg_err "Archived file is gone (cleaned up?): $file"; return 1; }
    msg_info "Reprinting job $jid ($title) for $user on $dest"
    submit_job "$file" "$dest" "$user" "$copies" 50 "reprint-of-$jid" 0
}

# -----------------------------------------------------------------------------
# CUPS log reports
# -----------------------------------------------------------------------------
page_log_report() {
    local log="$CUPS_LOG_DIR/page_log" filter_user=${1:-}
    [[ -r "$log" ]] || { msg_warn "No readable $log yet (print something, run as root)"; return 0; }
    section "CUPS page_log (last 20)  -  format set by setup: printer|user|job|time|page|count|..."
    local -a rows=()
    local p u j t pg c _b host name _rest pages
    while IFS='|' read -r p u j t pg c _b host name _rest; do
        # CUPS writes one "total" line per job: the count field = pages printed
        if [[ "$pg" == total ]]; then pages="$c"; else pages="page $pg x$c"; fi
        rows+=("$j|$p|$u|${t//[\[\]]/}|$pages|$host|${name:0:22}")
    done < <(tr -d '"' <"$log" | awk -F'|' -v u="$filter_user" 'NF>=9 && (u=="" || $2==u)' | tail -n 20)
    table_print "Job|Printer|User|Time|Pages|From host|Job name" "${rows[@]}"
    if ((${#rows[@]} == 0)); then
        msg_info "Older CUPS versions only log pages reported by drivers; our history DB is the fallback."
    fi
}

access_log_report() {
    local log="$CUPS_LOG_DIR/access_log"
    [[ -r "$log" ]] || { msg_warn "No readable $log (run as root)"; return 0; }
    # access_log line: host - user [date zone] "METHOD /path HTTP/1.1" status bytes ipp-op ipp-status
    section "CUPS access_log - IPP operations by count"
    local -a rows=()
    local count op max=0
    while read -r count op; do
        ((max == 0)) && max=$count          # first line is the biggest (sorted)
        rows+=("$op|$count|$(ascii_bar "$count" "$max" 20)")
    done < <(awk 'NF>=11 && $11!="-" {c[$11]++} END {for (k in c) print c[k], k}' "$log" | sort -rn | head -n 10)
    table_print "IPP operation|Requests|Share" "${rows[@]}"
    section "access_log - requests per client host"
    rows=()
    while read -r count op; do rows+=("$op|$count"); done \
        < <(awk '{c[$1]++} END {for (k in c) print c[k], k}' "$log" | sort -rn | head -n 10)
    table_print "Client host|Requests" "${rows[@]}"
}

jobs_per_user_chart() {
    section "Jobs and pages per user (from history)"
    local max u jobs pages
    max=$(awk -F'|' '{p[$3]+=$6*$7} END{m=1; for(k in p) if(p[k]>m) m=p[k]; print m}' "$HISTORY_DB")
    local -a rows=()
    while read -r u jobs pages; do
        rows+=("$u|$jobs|$pages|$(ascii_bar "$pages" "$max" 30)")
    done < <(awk -F'|' 'NF>=7 {j[$3]++; p[$3]+=$6*$7} END {for (k in j) print k, j[k], p[k]}' "$HISTORY_DB" | sort -k3 -rn)
    table_print "User|Jobs|Pages|Pages chart" "${rows[@]}"
}

# -----------------------------------------------------------------------------
# cleanup: delete old spool/archive/output files (called nightly by cron)
# -----------------------------------------------------------------------------
cleanup() {
    local n1 n2 n3
    n1=$(find "$SPOOL_DIR" -type f -mtime +"$SPOOL_KEEP_DAYS" -print -delete 2>/dev/null | wc -l)
    n2=$(find "$ARCHIVE_DIR" -type f -mtime +"$ARCHIVE_KEEP_DAYS" -print -delete 2>/dev/null | wc -l)
    n3=$(find "$OUTPUT_DIR" -type f -mtime +"$OUTPUT_KEEP_DAYS" -print -delete 2>/dev/null | wc -l)
    find "$ARCHIVE_DIR" -mindepth 1 -type d -empty -delete 2>/dev/null || true
    msg_ok "Cleanup: spool $n1, archive $n2, output $n3 file(s) removed"
    log_msg INFO "cleanup removed spool=$n1 archive=$n2 output=$n3"
}

storage_report() {
    section "Storage"
    local -a rows=()
    local d
    for d in "$SPOOL_DIR" "$ARCHIVE_DIR" "$OUTPUT_DIR"; do
        rows+=("$d|$(find "$d" -type f 2>/dev/null | wc -l)|$(du -sh "$d" 2>/dev/null | cut -f1)")
    done
    table_print "Folder|Files|Size" "${rows[@]}"
    msg_info "Keep: spool ${SPOOL_KEEP_DAYS}d, archive ${ARCHIVE_KEEP_DAYS}d, output ${OUTPUT_KEEP_DAYS}d (config/settings.conf)"
    if [[ -f /etc/cron.d/printer_system ]]; then
        msg_ok "Cron: $(grep -v '^#' /etc/cron.d/printer_system | head -n1)"
    else
        msg_warn "Cron job not installed (setup_server.sh creates it)"
    fi
}

# -----------------------------------------------------------------------------
# Interactive menu
# -----------------------------------------------------------------------------
pick_dest() {  # pick_dest VAR - show destinations and ask
    local -a dests
    mapfile -t dests < <(list_destinations)
    msg_info "Destinations: ${dests[*]}"
    ask "$1" "Printer or class" "$DEFAULT_PRINTER"
}

menu() {
    local c f d u n q t h filter
    while true; do
        clear_screen
        banner "MODULE 2 - FILE MANAGEMENT & JOB HISTORY" "validate | spool | archive | history | logs"
        cat <<EOF
  1) Validate a file            6) Reprint a job from archive
  2) Submit a file (validated)  7) CUPS page_log report
  3) Show job history           8) CUPS access_log report
  4) Search history             9) Jobs/pages per user chart
  5) Sync status from CUPS     10) Storage + auto-cleanup
  0) Back
EOF
        ask c "Choose"
        case "$c" in
            1) ask f "File path"; show_validation "$f" || true ;;
            2) ask f "File path"; pick_dest d; ask u "Print as user" "$(acting_user)"
               ask n "Copies" 1; ask q "Priority 1-100" 50; ask t "Title" "$(basename -- "$f")"
               h=0; confirm "Submit on hold?" && h=1
               submit_job "$f" "$d" "$u" "$n" "$q" "$t" "$h" || true ;;
            3) search_history "" ;;
            4) msg_info "Examples: user=alice   printer=Lab-Color,status=completed   date=2026-11-23"
               ask filter "Filter"; search_history "$filter" || true ;;
            5) sync_history && msg_ok "History synced with CUPS" ;;
            6) ask f "Job id to reprint"; reprint "$f" || true ;;
            7) ask u "Only user (empty = all)" ""; page_log_report "$u" ;;
            8) access_log_report ;;
            9) jobs_per_user_chart ;;
            10) storage_report; confirm "Run cleanup now?" && cleanup ;;
            0|q) return 0 ;;
            *) msg_err "Invalid choice" ;;
        esac
        pause
    done
}

# -----------------------------------------------------------------------------
main() {
    (($# == 0)) && { require_cups; menu; return; }
    local action="" file="" dest="$DEFAULT_PRINTER" user copies=1 prio=50 title="" hold=0 arg=""
    user=$(acting_user)
    while getopts ":v:s:d:u:n:q:t:Hyf:r:cPAh" opt; do
        case "$opt" in
            v) action=validate; file=$OPTARG ;;
            s) action=submit; file=$OPTARG ;;
            d) dest=$OPTARG ;;
            u) user=$OPTARG ;;
            n) copies=$OPTARG ;;
            q) prio=$OPTARG ;;
            t) title=$OPTARG ;;
            H) hold=1 ;;
            y) action=sync ;;
            f) action=search; arg=$OPTARG ;;
            r) action=reprint; arg=$OPTARG ;;
            c) action=cleanup ;;
            P) action=pagelog ;;
            A) action=accesslog ;;
            h) sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//'; return 0 ;;
            :) die "Option -$OPTARG needs a value" ;;
            \?) die "Unknown option -$OPTARG (use -h)" ;;
        esac
    done
    case "$action" in
        validate) show_validation "$file" ;;
        submit)   require_cups; submit_job "$file" "$dest" "$user" "$copies" "$prio" "$title" "$hold" ;;
        sync)     require_cups; sync_history; msg_ok "History synced" ;;
        search)   require_cups; search_history "$arg" ;;
        reprint)  require_cups; reprint "$arg" ;;
        cleanup)  cleanup ;;
        pagelog)  page_log_report ;;
        accesslog) access_log_report ;;
        *) die "Nothing to do (use -h)" ;;
    esac
}
main "$@"
