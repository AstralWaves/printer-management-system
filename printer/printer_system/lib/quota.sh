#!/bin/bash
# =============================================================================
#  lib/quota.sh  -  roles + script-level page quota (used by modules 1, 2, 5)
#
#  data/roles.db  : user|role                       (admin / staff / guest)
#  data/quota.db  : user|pages_used|period_start_epoch
#  All writes go through with_lock "quota" so parallel jobs cannot corrupt
#  the file (classic critical-section problem solved with flock).
# =============================================================================
[[ -n "${_PS_QUOTA_LOADED:-}" ]] && return 0
_PS_QUOTA_LOADED=1

# get_role USER -> admin | staff | guest
get_role() {
    local u=$1 r g
    r=$(awk -F'|' -v u="$u" '$1==u{print $2}' "$ROLES_DB" 2>/dev/null | tail -n1)
    if [[ -n "$r" ]]; then echo "$r"; return; fi
    [[ "$u" == "root" ]] && { echo "admin"; return; }
    # fall back to Linux group membership
    for r in admin staff guest; do
        g=${ROLE_GROUP[$r]}
        if id -nG "$u" 2>/dev/null | tr ' ' '\n' | grep -qx "$g"; then echo "$r"; return; fi
    done
    echo "guest"
}

# quota_limit USER -> pages allowed per period (0 = unlimited)
quota_limit() { local r; r=$(get_role "$1"); echo "${ROLE_QUOTA[$r]:-0}"; }

# quota_used USER -> pages used in the current period
quota_used() {
    local u=$1 now period line used start
    now=$(date +%s); period=$((QUOTA_PERIOD_DAYS * 86400))
    line=$(awk -F'|' -v u="$u" '$1==u' "$QUOTA_DB" 2>/dev/null | tail -n1)
    [[ -z "$line" ]] && { echo 0; return; }
    IFS='|' read -r _ used start <<<"$line"
    if ((now - start > period)); then echo 0; else echo "${used:-0}"; fi
}

# quota_check USER PAGES -> 0 if the job fits in the quota, 1 otherwise
quota_check() {
    local u=$1 pages=$2 limit used
    limit=$(quota_limit "$u")
    ((limit == 0)) && return 0
    used=$(quota_used "$u")
    ((used + pages <= limit))
}

# internal: rewrite the quota line for one user (called under the lock)
_quota_write() {
    local u=$1 new_used=$2 start=$3 tmp
    tmp=$(mktemp "${QUOTA_DB}.XXXX")
    awk -F'|' -v u="$u" '$1!=u' "$QUOTA_DB" >"$tmp" 2>/dev/null || true
    printf '%s|%s|%s\n' "$u" "$new_used" "$start" >>"$tmp"
    mv "$tmp" "$QUOTA_DB"
}
_quota_add() {
    local u=$1 pages=$2 now period line used=0 start
    now=$(date +%s); period=$((QUOTA_PERIOD_DAYS * 86400)); start=$now
    line=$(awk -F'|' -v u="$u" '$1==u' "$QUOTA_DB" 2>/dev/null | tail -n1)
    if [[ -n "$line" ]]; then
        IFS='|' read -r _ used start <<<"$line"
        if ((now - start > period)); then used=0; start=$now; fi
    fi
    _quota_write "$u" $((used + pages)) "$start"
}
quota_add()   { with_lock quota _quota_add "$1" "$2"; }
quota_reset() { with_lock quota _quota_write "$1" 0 "$(date +%s)"; }

# set_role USER ROLE  (roles.db is also protected by a lock)
_set_role() {
    local u=$1 r=$2 tmp
    tmp=$(mktemp "${ROLES_DB}.XXXX")
    awk -F'|' -v u="$u" '$1!=u' "$ROLES_DB" >"$tmp" 2>/dev/null || true
    [[ -n "$r" ]] && printf '%s|%s\n' "$u" "$r" >>"$tmp"
    mv "$tmp" "$ROLES_DB"
}
set_role()    { with_lock roles _set_role "$1" "$2"; }
remove_role() { with_lock roles _set_role "$1" ""; }

# can_use_printer USER PRINTER -> 0 if the user's role is allowed on it
can_use_printer() {
    local role allowed
    role=$(get_role "$1")
    allowed=${PRINTER_ROLES[$2]:-"admin staff guest"}
    [[ " $allowed " == *" $role "* ]]
}
