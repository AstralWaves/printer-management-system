#!/bin/bash
# shellcheck disable=SC2034,SC2120  # variables/functions here are used by the scripts that source this file
# =============================================================================
#  lib/common.sh  -  shared helper library for the CUPS Print Suite
#
#  Every script does:   source "<project>/lib/common.sh"
#  It provides:
#    * paths + configuration loading
#    * colors / icons (tput + ANSI)          -> C_RED, ICON_OK, status_dot ...
#    * messages and a file logger            -> msg_ok, msg_err, log_msg, audit
#    * box-drawing tables, banners, bars     -> table_print, banner, ascii_bar
#    * input validation helpers              -> ask, is_int, printer_exists ...
#    * safe shared-file access with flock    -> append_locked, with_lock
#    * small CUPS helpers                    -> list_printers, list_jobs ...
# =============================================================================

# Guard: only load once even if several scripts source it.
[[ -n "${_PS_COMMON_LOADED:-}" ]] && return 0
_PS_COMMON_LOADED=1

shopt -s extglob    # needed by the ANSI-stripping pattern below

# -----------------------------------------------------------------------------
# 1. Locale: keep UTF-8 for box characters, but make CUPS tools print plain
#    English + fixed date format so that awk/grep parsing is reliable.
# -----------------------------------------------------------------------------
unset LC_ALL
if locale -a 2>/dev/null | grep -qiE '^c\.utf-?8$'; then
    export LC_CTYPE=C.UTF-8
fi
export LC_MESSAGES=C LC_TIME=C LC_NUMERIC=C

# -----------------------------------------------------------------------------
# 2. Paths. PS_ROOT = where the code is, PS_HOME = where the data is.
#    Both can be overridden from the environment (useful for testing).
# -----------------------------------------------------------------------------
PS_ROOT="${PS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
PS_HOME="${PS_HOME:-/opt/printer_system}"
CONFIG_DIR="${PS_ROOT}/config"
MODULE_DIR="${PS_ROOT}/modules"
DATA_DIR="${PS_HOME}/data"
LOG_DIR="${PS_HOME}/logs"
SPOOL_DIR="${PS_HOME}/spool"
ARCHIVE_DIR="${PS_HOME}/archive"
OUTPUT_DIR="${PS_HOME}/output"
LOCK_DIR="${PS_HOME}/locks"
HISTORY_DB="${DATA_DIR}/job_history.db"     # our own job records
QUOTA_DB="${DATA_DIR}/quota.db"             # per-user page usage
ROLES_DB="${DATA_DIR}/roles.db"             # user -> role
SYSTEM_LOG="${LOG_DIR}/system.log"
AUDIT_LOG="${LOG_DIR}/audit.log"
CUPS_LOG_DIR="/var/log/cups"
PS_MODULE="${PS_MODULE:-core}"              # name written into log lines

# Load the user-editable configuration.
if [[ -r "${CONFIG_DIR}/settings.conf" ]]; then
    # shellcheck source=../config/settings.conf
    source "${CONFIG_DIR}/settings.conf"
fi

# -----------------------------------------------------------------------------
# 3. Colors and icons. Disabled automatically when output is not a terminal
#    or when NO_COLOR is set (https://no-color.org).
# -----------------------------------------------------------------------------
C_RED="" C_GREEN="" C_YELLOW="" C_BLUE="" C_MAGENTA="" C_CYAN="" C_BOLD="" C_DIM="" C_RESET=""
if [[ -t 1 && -z "${NO_COLOR:-}" ]] && command -v tput >/dev/null 2>&1 \
   && [[ "$(tput colors 2>/dev/null || echo 0)" -ge 8 ]]; then
    C_RED=$(tput setaf 1);  C_GREEN=$(tput setaf 2); C_YELLOW=$(tput setaf 3)
    C_BLUE=$(tput setaf 4); C_MAGENTA=$(tput setaf 5); C_CYAN=$(tput setaf 6)
    C_BOLD=$(tput bold);    C_DIM=$(tput dim 2>/dev/null || true); C_RESET=$(tput sgr0)
fi

# Box-drawing characters (fall back to ASCII if the terminal is not UTF-8).
if [[ "$(locale charmap 2>/dev/null)" == "UTF-8" ]]; then
    B_H="─" B_V="│" B_TL="┌" B_TM="┬" B_TR="┐" B_ML="├" B_MM="┼" B_MR="┤" B_BL="└" B_BM="┴" B_BR="┘"
    D_H="═" D_V="║" D_TL="╔" D_TR="╗" D_BL="╚" D_BR="╝"
    BAR_FULL="█" BAR_EMPTY="░" DOT="●"
    ICON_OK="✔" ICON_WARN="▲" ICON_ERR="✖" ICON_INFO="ℹ"
else
    B_H="-" B_V="|" B_TL="+" B_TM="+" B_TR="+" B_ML="+" B_MM="+" B_MR="+" B_BL="+" B_BM="+" B_BR="+"
    D_H="=" D_V="|" D_TL="+" D_TR="+" D_BL="+" D_BR="+"
    BAR_FULL="#" BAR_EMPTY="." DOT="*"
    ICON_OK="OK" ICON_WARN="!!" ICON_ERR="XX" ICON_INFO="i"
fi

# -----------------------------------------------------------------------------
# 4. Messages + logging
# -----------------------------------------------------------------------------
msg_info() { printf '%s%s%s %s\n' "$C_CYAN"   "$ICON_INFO" "$C_RESET" "$*"; }
msg_ok()   { printf '%s%s%s %s\n' "$C_GREEN"  "$ICON_OK"   "$C_RESET" "$*"; }
msg_warn() { printf '%s%s%s %s\n' "$C_YELLOW" "$ICON_WARN" "$C_RESET" "$*"; }
msg_err()  { printf '%s%s%s %s\n' "$C_RED"    "$ICON_ERR"  "$C_RESET" "$*" >&2; }
die()      { msg_err "$*"; exit 1; }

now_ts()   { date '+%Y-%m-%d %H:%M:%S'; }

# Who is really using the tool (even when run through sudo).
acting_user() { echo "${SUDO_USER:-${USER:-$(id -un)}}"; }

# append_locked FILE LINE  -  append one line while holding an exclusive flock,
# so two scripts writing at the same moment never mix their lines.
append_locked() {
    local file=$1; shift
    mkdir -p "$(dirname "$file")" 2>/dev/null || true
    {
        flock -w 5 9 || { echo "lock timeout on $file" >&2; return 1; }
        printf '%s\n' "$*" >&9
    } 9>>"$file"
}

# with_lock NAME COMMAND [ARGS...]  -  run a command while holding a named lock.
# Used for read-modify-write operations on shared data files.
with_lock() {
    local name=$1; shift
    mkdir -p "$LOCK_DIR" 2>/dev/null || true
    local lock_file="${LOCK_DIR}/${name}.lock"
    {
        if ! flock -w 10 8; then
            msg_err "Another process is holding the '${name}' lock. Try again."
            return 1
        fi
        "$@"
    } 8>"$lock_file"
}

# log_msg LEVEL TEXT  -> logs/system.log
log_msg() {
    local level=$1; shift
    append_locked "$SYSTEM_LOG" "[$(now_ts)] [$level] [$PS_MODULE] [$(acting_user)] $*" 2>/dev/null || true
}

# audit ACTION DETAILS -> logs/audit.log  (pipe separated, easy to grep/awk)
audit() {
    append_locked "$AUDIT_LOG" "$(now_ts)|$(acting_user)|$PS_MODULE|$1|${2:-}" 2>/dev/null || true
}

# -----------------------------------------------------------------------------
# 5. Screen helpers: banner, section header, tables, bars
# -----------------------------------------------------------------------------
_repeat() {  # _repeat CHAR COUNT
    local out="" i
    for ((i = 0; i < $2; i++)); do out+=$1; done
    printf '%s' "$out"
}

# Visible length of a string (ignores ANSI color codes). Result in $_VLEN.
_vlen() {
    local s=$1
    s=${s//$'\e'\[*([0-9;])m/}
    s=${s//$'\e(B'/}
    _VLEN=${#s}
}

clear_screen() { [[ -t 1 ]] && { tput clear 2>/dev/null || printf '\033c'; }; return 0; }

# banner "TITLE" "subtitle"  -  big double-line box shown at the top of modules
banner() {
    local title=$1 sub=${2:-} width=64
    local inner=$((width - 2))
    printf '%s%s%s%s%s\n' "$C_BLUE" "$D_TL" "$(_repeat "$D_H" "$inner")" "$D_TR" "$C_RESET"
    _banner_line "$C_BOLD$title" "$inner"
    [[ -n "$sub" ]] && _banner_line "$C_DIM$sub" "$inner"
    printf '%s%s%s%s%s\n' "$C_BLUE" "$D_BL" "$(_repeat "$D_H" "$inner")" "$D_BR" "$C_RESET"
}
_banner_line() {
    local text=$1 inner=$2 left right
    _vlen "$text"
    left=$(((inner - _VLEN) / 2)); ((left < 0)) && left=0
    right=$((inner - _VLEN - left)); ((right < 0)) && right=0
    printf '%s%s%s%*s%s%s%*s%s%s%s\n' "$C_BLUE" "$D_V" "$C_RESET" "$left" "" \
        "$text" "$C_RESET" "$right" "" "$C_BLUE" "$D_V" "$C_RESET"
}

# section "Title"  -  small underlined heading
section() {
    printf '\n%s%s %s%s\n' "$C_BOLD$C_CYAN" "$B_H$B_H" "$1" "$C_RESET"
}

# table_print "H1|H2|H3" "r1c1|r1c2|r1c3" "r2c1|..." ...
# Cells may contain color codes; widths are computed on visible text.
table_print() {
    local header=$1; shift
    local -a heads cells widths
    local row i ncol
    IFS='|' read -r -a heads <<<"$header"
    ncol=${#heads[@]}
    for ((i = 0; i < ncol; i++)); do widths[i]=${#heads[i]}; done
    for row in "$@"; do
        IFS='|' read -r -a cells <<<"$row"
        for ((i = 0; i < ncol; i++)); do
            _vlen "${cells[i]:-}"
            if ((_VLEN > widths[i])); then widths[i]=$_VLEN; fi
        done
    done
    _table_rule "$B_TL" "$B_TM" "$B_TR" "${widths[@]}"
    _table_row "$C_BOLD" "$header" "${widths[@]}"
    _table_rule "$B_ML" "$B_MM" "$B_MR" "${widths[@]}"
    if (($# == 0)); then
        local total=$((ncol * 3 - 1)) w
        for w in "${widths[@]}"; do total=$((total + w)); done
        printf '%s %s%-*s%s%s\n' "$B_V" "$C_DIM" "$((total - 2))" "(no data)" "$C_RESET" "$B_V"
    fi
    for row in "$@"; do _table_row "" "$row" "${widths[@]}"; done
    _table_rule "$B_BL" "$B_BM" "$B_BR" "${widths[@]}"
}
_table_rule() {
    local l=$1 m=$2 r=$3; shift 3
    local out=$l first=1 w
    for w in "$@"; do
        ((first)) || out+=$m
        first=0
        out+=$(_repeat "$B_H" $((w + 2)))
    done
    printf '%s%s%s\n' "$C_DIM" "$out$r" "$C_RESET"
}
_table_row() {
    local style=$1 row=$2; shift 2
    local -a cells
    local -a widths=("$@")
    local i out=""
    IFS='|' read -r -a cells <<<"$row"
    for ((i = 0; i < ${#widths[@]}; i++)); do
        _vlen "${cells[i]:-}"
        out+="${C_DIM}${B_V}${C_RESET} ${style}${cells[i]:-}${C_RESET}$(printf '%*s' $((widths[i] - _VLEN)) '') "
    done
    printf '%s%s%s%s\n' "$out" "$C_DIM" "$B_V" "$C_RESET"
}

# ascii_bar VALUE MAX [WIDTH]  -> colored bar  (green <70%, yellow <90%, red)
ascii_bar() {
    local val=$1 max=$2 width=${3:-25} pct filled color
    ((max <= 0)) && max=1
    pct=$((val * 100 / max)); ((pct > 100)) && pct=100
    filled=$((pct * width / 100))
    if ((pct < 70)); then color=$C_GREEN; elif ((pct < 90)); then color=$C_YELLOW; else color=$C_RED; fi
    printf '%s%s%s%s%s' "$color" "$(_repeat "$BAR_FULL" "$filled")" "$C_DIM" \
        "$(_repeat "$BAR_EMPTY" $((width - filled)))" "$C_RESET"
}

# status_dot STATE  -> colored ● + word (idle / processing / stopped ...)
status_dot() {
    case "$1" in
        idle|ok|accepting|completed|running) printf '%s%s %s%s' "$C_GREEN"  "$DOT" "$1" "$C_RESET" ;;
        processing|printing|held|pending|warn|suspended) printf '%s%s %s%s' "$C_YELLOW" "$DOT" "$1" "$C_RESET" ;;
        *) printf '%s%s %s%s' "$C_RED" "$DOT" "$1" "$C_RESET" ;;
    esac
}

# badge ok|warn|skipped|bad "text"  -> colored ● followed by text
badge() {
    local color
    case "$1" in ok) color=$C_GREEN ;; warn) color=$C_YELLOW ;; skipped) color=$C_DIM ;; *) color=$C_RED ;; esac
    printf '%s%s %s%s' "$color" "$DOT" "$2" "$C_RESET"
}

pause() { [[ -t 0 ]] && read -r -p "${C_DIM}Press Enter to continue...${C_RESET}" _; return 0; }

# -----------------------------------------------------------------------------
# 6. Input + validation
# -----------------------------------------------------------------------------
# ask VARNAME "Prompt" [default]
ask() {
    local __var=$1 __prompt=$2 __def=${3:-} __ans
    local __p="${C_BOLD}?${C_RESET} ${__prompt}: "
    [[ -n "$__def" ]] && __p="${C_BOLD}?${C_RESET} ${__prompt} [${__def}]: "
    if ! read -r -p "$__p" __ans; then   # Ctrl-D / end of input -> leave cleanly
        echo; exit 0
    fi
    __ans=${__ans:-$__def}
    printf -v "$__var" '%s' "$__ans"
}

confirm() {  # confirm "Question"  -> returns 0 for yes
    local a
    read -r -p "${C_YELLOW}?${C_RESET} $1 [y/N]: " a || true
    [[ "$a" =~ ^[Yy]([Ee][Ss])?$ ]]
}

is_int()       { [[ "$1" =~ ^[0-9]+$ ]]; }
is_pos_int()   { [[ "$1" =~ ^[0-9]+$ ]] && (($1 > 0)); }
in_range()     { is_int "$1" && (($1 >= $2 && $1 <= $3)); }
is_safe_name() { [[ "$1" =~ ^[A-Za-z0-9_.-]{1,64}$ ]]; }
user_exists()  { id -u "$1" >/dev/null 2>&1; }
is_date()      { [[ "$1" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; }

require_root() {
    [[ $EUID -eq 0 ]] || die "This action needs root. Run with: sudo $0 $*"
}
require_cmd() {
    local c missing=()
    for c in "$@"; do command -v "$c" >/dev/null 2>&1 || missing+=("$c"); done
    ((${#missing[@]} == 0)) || die "Missing command(s): ${missing[*]}  (run setup/setup_server.sh)"
}

# Make sure the data folders exist (silently, when we have permission).
ensure_dirs() {
    mkdir -p "$DATA_DIR" "$LOG_DIR" "$SPOOL_DIR" "$ARCHIVE_DIR" "$OUTPUT_DIR" "$LOCK_DIR" 2>/dev/null || true
    touch "$HISTORY_DB" "$QUOTA_DB" "$ROLES_DB" "$SYSTEM_LOG" "$AUDIT_LOG" 2>/dev/null || true
}

# -----------------------------------------------------------------------------
# 7. CUPS helpers (all parsing done with LC_MESSAGES=C, see section 1)
# -----------------------------------------------------------------------------
# port_listening PORT [tcp|udp] -> 0 if something listens on this machine
port_listening() {
    local port=$1 proto=${2:-tcp}
    if command -v ss >/dev/null 2>&1; then
        local flag="-ltnH"; [[ "$proto" == udp ]] && flag="-lunH"
        ss "$flag" 2>/dev/null | awk '{print $4}' | grep -qE "[:.]${port}$"
    elif [[ "$proto" == tcp ]]; then
        (exec 3<>"/dev/tcp/127.0.0.1/${port}") 2>/dev/null   # Bash built-in TCP connect
    else
        return 1
    fi
}

cups_running() { lpstat -r 2>/dev/null | grep -q "is running"; }

require_cups() {
    require_cmd lpstat lp lpadmin cancel
    cups_running || die "CUPS scheduler is not running. Start it: sudo systemctl start cups"
}

list_classes()  { lpstat -c 2>/dev/null | awk '/^members of class /{c=$4; sub(/:$/,"",c); print c}'; }
# lpstat -p also lists classes, so remove them to get real printers only
list_printers() {
    local classes
    classes=$(list_classes | tr '\n' ' ')
    lpstat -p 2>/dev/null | awk -v cl=" $classes" '/^printer / && index(cl, " " $2 " ") == 0 {print $2}'
}
list_destinations() { list_printers; list_classes; }
# printer_message NAME -> current printer-state-message (e.g. "Printing job 7: 40%")
printer_message() { lpstat -p "$1" 2>/dev/null | awk 'NR==2 && /^[ \t]/ {sub(/^[ \t]+/, ""); print}'; }

printer_exists() { [[ -n "$1" ]] && lpstat -a "$1" >/dev/null 2>&1; }

# printer_state NAME -> idle | processing | disabled
printer_state() {
    local line
    line=$(lpstat -p "$1" 2>/dev/null | head -n1)
    case "$line" in
        *" disabled"*) echo "disabled" ;;
        *"now printing"*) echo "processing" ;;
        *" idle"*) echo "idle" ;;
        *) echo "unknown" ;;
    esac
}
printer_accepting() { lpstat -a "$1" 2>/dev/null | grep -q "not accepting" && echo "no" || echo "yes"; }

# list_jobs [DEST]
#   -> one line per not-completed job:  id|dest|user|size|state|priority|status
#   state comes from the "Alerts:" line of  lpstat -l  (job-printing, hold...)
#   priority comes from IPP (ipptool + config/get-jobs-priority.test)
list_jobs() {
    local prio=""
    if command -v ipptool >/dev/null 2>&1 && [[ -r "$CONFIG_DIR/get-jobs-priority.test" ]]; then
        prio=$(ipptool -c ipp://localhost/ "$CONFIG_DIR/get-jobs-priority.test" 2>/dev/null \
               | tail -n +2 | tr '\n' ';' || true)
    fi
    lpstat -l -W not-completed -o ${1:+"$1"} 2>/dev/null | awk -v prio="$prio" '
        BEGIN { n = split(prio, L, ";")
                for (i = 1; i <= n; i++) { split(L[i], f, ","); if (f[1] != "") P[f[1]] = f[2] } }
        function flush() {
            if (jid != "") print jid "|" dest "|" user "|" size "|" state "|" ((jid in P) ? P[jid] : "-") "|" status
        }
        /^[^ \t]/ { flush(); m = split($1, p, "-"); jid = p[m]
                    dest = substr($1, 1, length($1) - length(jid) - 1)
                    user = $2; size = $3; state = "pending"; status = ""; next }
        /Alerts:/ { if ($0 ~ /job-printing/) state = "processing"
                    else if ($0 ~ /hold-until/) state = "held" }
        /Status:/ { s = $0; sub(/^[ \t]*Status: /, "", s); gsub(/\|/, "/", s); status = s }
        END { flush() }'
}

job_exists() { list_jobs | cut -d'|' -f1 | grep -qx -- "$1"; }

# job_field ID FIELD_NO -> one field of list_jobs for that job (2=dest 3=user 5=state)
job_field() { list_jobs | awk -F'|' -v j="$1" -v f="$2" '$1==j{print $f}'; }
job_state() { job_field "$1" 5; }

# parse_job_id "request id is Lab-Color-12 (1 file(s))" -> 12
parse_job_id() { grep -oE -- '-[0-9]+ \(' <<<"$1" | tr -dc '0-9'; }

# job_completed ID -> 0 if the job is in the completed list
job_completed() { lpstat -W completed -o 2>/dev/null | awk '{print $1}' | grep -qE -- "-${1}$"; }

# count_pages FILE -> estimated page count (pdfinfo for PDF, 60 lines/page text)
count_pages() {
    local f=$1 mime pages lines
    mime=$(file --mime-type -b "$f" 2>/dev/null || echo unknown)
    case "$mime" in
        application/pdf)
            pages=$(pdfinfo "$f" 2>/dev/null | awk '/^Pages:/{print $2}') ;;
        application/postscript)
            pages=$(grep -c '^%%Page:' "$f" 2>/dev/null || true) ;;
        text/*)
            lines=$(wc -l <"$f"); pages=$(((lines + 59) / 60)) ;;
        *) pages=1 ;;
    esac
    is_pos_int "${pages:-0}" || pages=1
    echo "$pages"
}
