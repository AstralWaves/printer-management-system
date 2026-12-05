#!/bin/bash
# =============================================================================
#  modules/05_access_quota.sh  -  MODULE 5: User Access Control & Print Quota
#
#  Two layers of protection (defence in depth):
#   CUPS layer   : lpadmin -u allow:root,@printstaff,...   (per printer ACL)
#                  lpadmin -o job-quota-period / job-page-limit (CUPS quota)
#                  cupsd.conf <Policy> blocks (default / campus)
#   Script layer : roles admin/staff/guest (Linux groups printadmin/...),
#                  per-user page quota per period (data/quota.db),
#                  audit trail of every decision (logs/audit.log)
#
#  CLI usage:
#    05_access_quota.sh -a               apply ACLs + CUPS quotas to all printers
#    05_access_quota.sh -s               show policies
#    05_access_quota.sh -u USER:ROLE     set role (admin|staff|guest)
#    05_access_quota.sh -b USER          block (suspend) a user
#    05_access_quota.sh -Q               quota report     -r USER  reset quota
#    05_access_quota.sh -t USER:PRINTER  test if USER may print on PRINTER
#    05_access_quota.sh -L               audit log        -D       create demo users
# =============================================================================
set -euo pipefail
export PS_MODULE="access"
# shellcheck source=../lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/common.sh"
# shellcheck source=../lib/quota.sh
source "$PS_ROOT/lib/quota.sh"
ensure_dirs

ROLES=(admin staff guest)
is_role() { [[ " ${ROLES[*]} " == *" $1 "* ]]; }

# -----------------------------------------------------------------------------
# CUPS layer
# -----------------------------------------------------------------------------
apply_policies() {
    require_root
    local p roles r allow limit
    section "Applying printer ACLs and CUPS quotas"
    for p in "${!PRINTER_ROLES[@]}"; do
        printer_exists "$p" || { msg_warn "$p does not exist - skipped"; continue; }
        roles=${PRINTER_ROLES[$p]}
        allow="root"
        for r in $roles; do allow+=",@${ROLE_GROUP[$r]}"; done
        lpadmin -p "$p" -u "allow:$allow"
        limit=${CUPS_PAGE_LIMIT[$p]:-0}
        if ((limit > 0)); then
            lpadmin -p "$p" -o job-quota-period="$CUPS_QUOTA_PERIOD" -o job-page-limit="$limit"
        fi
        msg_ok "$(printf '%-12s allow:%-40s CUPS page-limit: %s' "$p" "$allow" "$( ((limit > 0)) && echo "$limit per ${CUPS_QUOTA_PERIOD}s" || echo none)")"
    done
    audit "APPLY_POLICIES" "printers=${!PRINTER_ROLES[*]}"
    log_msg INFO "ACLs and CUPS quotas applied"
}

# cups_conf DEST KEY -> value(s) of KEY inside the <Printer DEST> or <Class DEST>
# block of /etc/cups/printers.conf / classes.conf (comma separated if repeated).
# These files are what CUPS itself enforces (AllowUser, PageLimit, OpPolicy...).
cups_conf() {
    awk -v d="$1" -v k="$2" '
        /^<(Default)?(Printer|Class) / { cur = $2; sub(/>$/, "", cur); next }
        /^<\/(Printer|Class)>/ { cur = ""; next }
        cur == d && $1 == k { v = v (v == "" ? "" : ",") $2 }
        END { print v }' /etc/cups/printers.conf /etc/cups/classes.conf 2>/dev/null || true
}

show_policies() {
    local -a rows=()
    local p allowed denied limit period pol
    while read -r p; do
        allowed=$(cups_conf "$p" AllowUser); denied=$(cups_conf "$p" DenyUser)
        limit=$(cups_conf "$p" PageLimit); period=$(cups_conf "$p" QuotaPeriod)
        pol=$(cups_conf "$p" OpPolicy)
        [[ "$limit" == 0 ]] && limit=""
        [[ "$period" == 0 ]] && period=""
        rows+=("$p|${allowed:-${C_DIM}(everyone)${C_RESET}}|${denied:--}|${limit:--}|${period:--}|${pol:-default}|${PRINTER_ROLES[$p]:-all}")
    done < <(list_destinations)
    section "CUPS access control per destination"
    table_print "Destination|Allowed (CUPS)|Denied|Page limit|Period (s)|Op policy|Roles (script)" "${rows[@]}"

    section "Roles = Linux groups"
    rows=()
    local r g members
    for r in "${ROLES[@]}"; do
        g=${ROLE_GROUP[$r]}
        members=$(getent group "$g" 2>/dev/null | cut -d: -f4)
        rows+=("$r|$g|${members:-${C_DIM}(none)${C_RESET}}|$( ((${ROLE_QUOTA[$r]} == 0)) && echo unlimited || echo "${ROLE_QUOTA[$r]} pages/${QUOTA_PERIOD_DAYS}d")")
    done
    table_print "Role|Linux group|Members|Script quota" "${rows[@]}"

    section "Operation policies defined in /etc/cups/cupsd.conf"
    grep -oE '^<Policy [a-z]+' /etc/cups/cupsd.conf 2>/dev/null | sed 's/<Policy /   • /' || true
}

set_op_policy() {
    require_root
    printer_exists "$1" || { msg_err "Unknown printer $1"; return 1; }
    grep -q "^<Policy $2>" /etc/cups/cupsd.conf || { msg_err "Policy '$2' not in cupsd.conf"; return 1; }
    lpadmin -p "$1" -o printer-op-policy="$2"
    msg_ok "$1 now uses operation policy '$2'"
    audit "OP_POLICY" "printer=$1 policy=$2"
}

# -----------------------------------------------------------------------------
# Script layer: roles
# -----------------------------------------------------------------------------
assign_role() {  # assign_role USER ROLE
    local u=$1 role=$2 r
    require_root
    user_exists "$u" || { msg_err "No Linux user '$u' (create with: sudo adduser $u)"; return 1; }
    is_role "$role" || { msg_err "Role must be one of: ${ROLES[*]}"; return 1; }
    for r in "${ROLES[@]}"; do gpasswd -d "$u" "${ROLE_GROUP[$r]}" >/dev/null 2>&1 || true; done
    usermod -aG "${ROLE_GROUP[$role]}" "$u"
    set_role "$u" "$role"
    msg_ok "$u -> role $role (group ${ROLE_GROUP[$role]}, quota $(quota_limit "$u"))"
    audit "ROLE" "user=$u role=$role"
}

block_user() {
    local u=$1 r
    require_root
    user_exists "$u" || { msg_err "No Linux user '$u'"; return 1; }
    for r in "${ROLES[@]}"; do gpasswd -d "$u" "${ROLE_GROUP[$r]}" >/dev/null 2>&1 || true; done
    set_role "$u" blocked
    msg_ok "$u is blocked: removed from all print groups, CUPS ACLs now refuse $u"
    audit "BLOCK" "user=$u"
}

create_demo_users() {
    require_root
    local entry u r
    for entry in "${DEMO_USERS[@]}"; do
        u=${entry%%:*}; r=${entry#*:}
        if ! user_exists "$u"; then
            useradd -m -s /bin/bash "$u" && msg_ok "Created Linux user $u"
        fi
        assign_role "$u" "$r"
    done
}

# -----------------------------------------------------------------------------
# Quota
# -----------------------------------------------------------------------------
quota_report() {
    local -a rows=()
    local u role used limit left bar
    local -a users
    mapfile -t users < <( { cut -d'|' -f1 "$ROLES_DB"; cut -d'|' -f1 "$QUOTA_DB"; } 2>/dev/null | sort -u | grep -v '^$' || true)
    for u in "${users[@]}"; do
        role=$(get_role "$u"); used=$(quota_used "$u"); limit=$(quota_limit "$u")
        if [[ "$role" == blocked ]]; then
            bar="${C_RED}blocked${C_RESET}"; left="-"; limit="-"
        elif ((limit == 0)); then
            bar="${C_GREEN}unlimited${C_RESET}"; left="∞"
        else
            bar="$(ascii_bar "$used" "$limit" 25) $((used * 100 / limit))%"; left=$((limit - used)); ((left < 0)) && left=0
        fi
        rows+=("$u|$role|$used|$limit|$left|$bar")
    done
    section "Page quota per user (period ${QUOTA_PERIOD_DAYS} days)"
    table_print "User|Role|Used|Limit|Left|Usage" "${rows[@]}"
}

reset_user_quota() {
    require_root
    user_exists "$1" || { msg_err "No Linux user '$1'"; return 1; }
    quota_reset "$1" && msg_ok "Quota of $1 reset to 0"
    audit "QUOTA_RESET" "user=$1"
}

# -----------------------------------------------------------------------------
# Test: would USER be allowed to print on PRINTER?  Checks both layers.
# -----------------------------------------------------------------------------
test_access() {
    local u=$1 p=$2 out id script cups
    user_exists "$u" || { msg_err "No Linux user '$u'"; return 1; }
    printer_exists "$p" || { msg_err "Unknown printer '$p'"; return 1; }
    if can_use_printer "$u" "$p"; then
        if quota_check "$u" 1; then script="$(badge ok "allowed")"; else script="$(badge bad "quota exhausted")"; fi
    else
        script="$(badge bad "role '$(get_role "$u")' not allowed")"
    fi
    # Real CUPS check: submit a held job as USER, then cancel it.
    if out=$(lp -U "$u" -d "$p" -H hold -t "access-test" /etc/hostname 2>&1); then
        id=$(parse_job_id "$out"); cancel "$id" 2>/dev/null || true
        cups="$(badge ok "accepted (test job $id cancelled)")"
    else
        cups="$(badge bad "${out#lp: }")"
    fi
    section "Access test: $u -> $p"
    table_print "Layer|Result" "Script (role + quota)|$script" "CUPS (ACL + quota)|$cups"
    audit "ACCESS_TEST" "user=$u printer=$p"
}

# -----------------------------------------------------------------------------
# Audit log viewer
# -----------------------------------------------------------------------------
show_audit() {
    local filter=${1:-} t u m a d
    local -a rows=()
    while IFS='|' read -r t u m a d; do
        case "$a" in DENY|BLOCK|SIM_ERROR|SIGNAL*) a="${C_RED}$a${C_RESET}" ;; SUBMIT) a="${C_GREEN}$a${C_RESET}" ;; esac
        rows+=("$t|$u|$m|$a|${d:0:50}")
    done < <(grep -i -- "${filter}" "$AUDIT_LOG" 2>/dev/null | tail -n 25)
    section "Audit log (last 25${filter:+, filter: $filter})  -  $AUDIT_LOG"
    table_print "Time|By|Module|Action|Details" "${rows[@]}"
    section "Actions summary"
    local max=0 count act
    rows=()
    while read -r count act; do
        ((max == 0)) && max=$count
        rows+=("$act|$count|$(ascii_bar "$count" "$max" 25)")
    done < <(awk -F'|' 'NF>=4 {c[$4]++} END {for (k in c) print c[k], k}' "$AUDIT_LOG" 2>/dev/null | sort -rn | head -n 10)
    table_print "Action|Count|Share" "${rows[@]}"
}

# -----------------------------------------------------------------------------
menu() {
    local c a b
    while true; do
        clear_screen
        banner "MODULE 5 - USER ACCESS CONTROL & PRINT QUOTA" "lpadmin -u allow/deny | groups | quotas | audit"
        quota_report
        cat <<EOF

  1) Show policies (CUPS ACLs, roles, op-policies)   2) Apply ACLs + CUPS quotas
  3) Assign role to user                             4) Block a user
  5) Create demo users (alice, bob, carol)           6) Test access user -> printer
  7) Reset a user's quota                            8) Set printer op-policy
  9) Audit log                                       0) Back
EOF
        ask c "Choose"
        case "$c" in
            1) show_policies ;;
            2) apply_policies || true ;;
            3) ask a "User"; ask b "Role (admin|staff|guest)" staff; assign_role "$a" "$b" || true ;;
            4) ask a "User"; confirm "Block $a from all printers?" && { block_user "$a" || true; } ;;
            5) create_demo_users || true ;;
            6) ask a "User"; ask b "Printer" Lab-Color; test_access "$a" "$b" || true ;;
            7) ask a "User"; reset_user_quota "$a" || true ;;
            8) ask a "Printer" Lab-Color; ask b "Policy (default|campus)" campus; set_op_policy "$a" "$b" || true ;;
            9) ask a "Filter text (empty = all)" ""; show_audit "$a" ;;
            0|q) return 0 ;;
            *) msg_err "Invalid choice" ;;
        esac
        pause
    done
}

main() {
    require_cups
    (($# == 0)) && { menu; return; }
    local rc=0
    while getopts ":asu:b:Qr:t:LDh" opt; do
        case "$opt" in
            a) apply_policies ;;
            s) show_policies ;;
            u) [[ "$OPTARG" == *:* ]] || die "Use USER:ROLE"; assign_role "${OPTARG%%:*}" "${OPTARG#*:}" || rc=1 ;;
            b) block_user "$OPTARG" || rc=1 ;;
            Q) quota_report ;;
            r) reset_user_quota "$OPTARG" || rc=1 ;;
            t) [[ "$OPTARG" == *:* ]] || die "Use USER:PRINTER"; test_access "${OPTARG%%:*}" "${OPTARG#*:}" || rc=1 ;;
            L) show_audit "" ;;
            D) create_demo_users ;;
            h) sed -n '2,21p' "$0" | sed 's/^# \{0,1\}//' ;;
            :) die "Option -$OPTARG needs a value" ;;
            \?) die "Unknown option -$OPTARG (use -h)" ;;
        esac
    done
    return "$rc"
}
main "$@"
