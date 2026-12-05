#!/bin/bash
# =============================================================================
#  setup/protocol_test.sh  -  network printing protocols: comparison + live tests
#
#  1. Prints a comparison table of IPP, LPD/LPR, SMB, AppSocket/JetDirect, mDNS
#  2. Shows which protocol ports are listening on this server (ss)
#  3. Live tests:
#       IPP  : ipptool Get-Printer-Attributes + a job sent with lp -h (IPP)
#       LPD  : a temporary queue with lpd://localhost/... sends via RFC 1179
#       SMB  : smbclient -L (only if Samba is installed)
#       9100 : AppSocket test with a netcat listener (only with -j)
#       mDNS : avahi-browse for _ipp._tcp adverts
#
#  Usage: sudo ./setup/protocol_test.sh [-p PRINTER] [-j] [-c]
#     -p NAME  printer to test (default Office-PDF)
#     -j       also run the AppSocket/JetDirect (port 9100) test
#     -c       only print the comparison table
# =============================================================================
set -euo pipefail
export PS_MODULE="protocols"
# shellcheck source=../lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/common.sh"

PRINTER="Office-PDF" DO_JETDIRECT=0 ONLY_TABLE=0
while getopts ":p:jch" opt; do
    case "$opt" in
        p) PRINTER=$OPTARG ;;
        j) DO_JETDIRECT=1 ;;
        c) ONLY_TABLE=1 ;;
        h) sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) die "Bad option (use -h)" ;;
    esac
done

banner "NETWORK PRINTING PROTOCOLS" "IPP  |  LPD  |  SMB  |  AppSocket  |  mDNS"

section "Comparison"
table_print "Protocol|Port|Transport|Job status/feedback|Security|Device URI example|Typical use" \
    "IPP / IPPS|631|HTTP over TCP|Rich (job + printer states)|TLS, auth (Basic)|ipp://srv:631/printers/P|Modern default, driverless" \
    "LPD / LPR|515|Raw TCP (RFC 1179)|Minimal (queue list)|None|lpd://srv/P|Legacy Unix, old printers" \
    "SMB / CIFS|445|SMB over TCP|Via Windows spooler|NTLM/Kerberos|smb://srv/P|Windows clients (Samba)" \
    "AppSocket / JetDirect|9100|Raw TCP stream|None (one-way)|None|socket://printer:9100|Direct to network printers" \
    "Bonjour / mDNS-SD|5353/udp|Multicast DNS|Discovery only|-|dnssd://...|Zero-config discovery"
((ONLY_TABLE)) && exit 0

require_root
require_cups
printer_exists "$PRINTER" || die "Printer '$PRINTER' not found (run setup_server.sh first)"

section "Listening ports on this server (ss -ltnu)"
declare -A PORTPROTO=([5353]=udp)
declare -A PORTNAME=([631]="IPP (cupsd)" [515]="LPD (cups-lpd)" [445]="SMB (smbd)" [9100]="AppSocket" [5353]="mDNS (avahi)")
port_rows=()
for port in 631 515 445 9100 5353; do
    if port_listening "$port" "${PORTPROTO[$port]:-tcp}"; then
        port_rows+=("$port|${PORTNAME[$port]}|$(badge ok "listening")")
    else
        port_rows+=("$port|${PORTNAME[$port]}|$(status_dot closed)")
    fi
done
table_print "Port|Service|State" "${port_rows[@]}"

TEST_FILE=$(mktemp /tmp/proto-test-XXXX.txt)
CLEANUP_QUEUES=()
cleanup() {
    rm -f "$TEST_FILE"
    local q
    for q in "${CLEANUP_QUEUES[@]}"; do lpadmin -x "$q" 2>/dev/null || true; done
    [[ -n "${NC_PID:-}" ]] && kill "$NC_PID" 2>/dev/null
    return 0
}
trap cleanup EXIT
printf 'Protocol test page\nHost: %s\nTime: %s\n' "$(hostname)" "$(now_ts)" >"$TEST_FILE"

# wait_done JOBID [SECONDS] -> 0 when the job is in the completed list
wait_done() {
    local id=$1 limit=${2:-30} i
    for ((i = 0; i < limit; i++)); do
        lpstat -W completed -o 2>/dev/null | awk '{print $1}' | grep -qE -- "-${id}$" && return 0
        sleep 1
    done
    return 1
}
count_jobs() { lpstat -W all -o "$1" 2>/dev/null | wc -l; }

results=()
record() { results+=("$1|$2|$3"); }

# ---------------------------------------------------------------- IPP
section "IPP test"
if command -v ipptool >/dev/null 2>&1; then
    if ipptool -t "ipp://localhost:631/printers/${PRINTER}" get-printer-attributes.test >/dev/null 2>&1; then
        msg_ok "ipptool Get-Printer-Attributes: PASS"
        record "IPP" "Get-Printer-Attributes (ipptool)" "$(badge ok "PASS")"
    else
        msg_err "ipptool Get-Printer-Attributes: FAIL"
        record "IPP" "Get-Printer-Attributes (ipptool)" "$(badge bad "FAIL")"
    fi
fi
if out=$(lp -h localhost:631 -d "$PRINTER" -t "ipp-protocol-test" "$TEST_FILE" 2>&1); then
    id=$(grep -oE -- '-[0-9]+ ' <<<"$out" | tr -dc '0-9')
    msg_info "$out"
    if wait_done "$id" 30; then
        msg_ok "IPP job $id completed"
        record "IPP" "Print job via lp -h localhost:631" "$(badge ok "PASS (job $id)")"
    else
        record "IPP" "Print job via lp -h localhost:631" "$(badge warn "job $id not finished")"
    fi
else
    record "IPP" "Print job via lp -h localhost:631" "$(badge bad "$out")"
fi

# ---------------------------------------------------------------- LPD
section "LPD test"
if port_listening 515; then
    before=$(count_jobs "$PRINTER")
    lpadmin -p LPD-Test -E -v "lpd://localhost/${PRINTER}" >/dev/null 2>&1
    CLEANUP_QUEUES+=(LPD-Test)
    msg_info "Temporary queue LPD-Test -> lpd://localhost/${PRINTER}"
    out=$(lp -d LPD-Test -t "lpd-protocol-test" "$TEST_FILE" 2>&1) || true
    msg_info "$out"
    ok=0
    for _ in {1..30}; do
        if (($(count_jobs "$PRINTER") > before)); then ok=1; break; fi
        sleep 1
    done
    if ((ok)); then
        msg_ok "Job arrived on $PRINTER through cups-lpd (port 515)"
        record "LPD" "LPR client queue -> cups-lpd:515" "$(badge ok "PASS")"
    else
        record "LPD" "LPR client queue -> cups-lpd:515" "$(badge bad "no job arrived")"
    fi
else
    msg_warn "Port 515 closed - enable cups-lpd.socket (setup_server.sh does this)"
    record "LPD" "LPR client queue -> cups-lpd:515" "$(badge skipped "port closed")"
fi

# ---------------------------------------------------------------- SMB
section "SMB test"
if command -v smbclient >/dev/null 2>&1; then
    if smbclient -L localhost -N 2>/dev/null | grep -i ' Printer ' | sed 's/^/   /'; then
        record "SMB" "smbclient -L localhost" "$(badge ok "printers shared")"
    else
        record "SMB" "smbclient -L localhost" "$(badge warn "no printer shares")"
    fi
else
    msg_info "Samba not installed (run setup_server.sh -s to enable)"
    record "SMB" "smbclient -L localhost" "$(badge skipped "not installed")"
fi

# ---------------------------------------------------------------- AppSocket
section "AppSocket / JetDirect test"
if ((DO_JETDIRECT)) && command -v nc >/dev/null 2>&1; then
    SINK=$(mktemp /tmp/jetdirect-XXXX.prn)
    # A fake "network printer": netcat listening on 9100 and saving the stream
    (nc -l 9100 >"$SINK" 2>/dev/null || nc -l -p 9100 >"$SINK" 2>/dev/null) &
    NC_PID=$!
    sleep 1
    lpadmin -p JetDirect-Test -E -v socket://localhost:9100 >/dev/null 2>&1
    CLEANUP_QUEUES+=(JetDirect-Test)
    lp -d JetDirect-Test -t "jetdirect-test" "$TEST_FILE" >/dev/null 2>&1 || true
    for _ in {1..15}; do [[ -s "$SINK" ]] && break; sleep 1; done
    if [[ -s "$SINK" ]]; then
        msg_ok "Received $(wc -c <"$SINK") bytes on port 9100"
        record "AppSocket" "socket://localhost:9100 -> nc" "$(badge ok "PASS")"
    else
        record "AppSocket" "socket://localhost:9100 -> nc" "$(badge bad "no data")"
    fi
    rm -f "$SINK"
else
    msg_info "Skipped (use -j; needs netcat)"
    record "AppSocket" "socket://localhost:9100 -> nc" "$(badge skipped "use -j")"
fi

# ---------------------------------------------------------------- mDNS
section "Bonjour / mDNS"
if command -v avahi-browse >/dev/null 2>&1 && pgrep -x avahi-daemon >/dev/null; then
    n=$(timeout 6 avahi-browse -rtp _ipp._tcp 2>/dev/null | grep -c '^=' || true)
    record "mDNS" "avahi-browse _ipp._tcp" "$(badge ok "$n advert(s)")"
else
    record "mDNS" "avahi-browse _ipp._tcp" "$(badge skipped "avahi not running")"
fi

section "Results"
table_print "Protocol|Test|Result" "${results[@]}"
audit "protocol_test" "$(printf '%s; ' "${results[@]}" | sed 's/\x1b\[[0-9;]*m//g; s/\x1b(B//g')"
