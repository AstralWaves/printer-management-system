#!/bin/bash
# =============================================================================
#  setup/setup_client.sh  -  configure a CLIENT machine/VM to print to the server
#
#  Run this on the second VM (or another PC on the same network).
#  It creates local queues that point to the server with two protocols:
#     Remote-Office-IPP   ipp://SERVER:631/printers/Office-PDF   (IPP)
#     Remote-Office-LPD   lpd://SERVER/Office-PDF                (LPD)
#     Remote-Pool         ipp://SERVER:631/classes/Campus-Pool   (class)
#  then sends a test page through each one.
#
#  Usage:  sudo ./setup/setup_client.sh -s SERVER_IP [-p PRINTER] [-S] [-t]
#     -s IP   print server address (required)
#     -p NAME server printer to use (default Office-PDF)
#     -S      skip apt-get
#     -t      only run the tests (queues already exist)
# =============================================================================
set -euo pipefail
export PS_MODULE="client"
# shellcheck source=../lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/common.sh"

SERVER="" PRINTER="Office-PDF" SKIP_APT=0 TEST_ONLY=0
while getopts ":s:p:Sth" opt; do
    case "$opt" in
        s) SERVER=$OPTARG ;;
        p) PRINTER=$OPTARG ;;
        S) SKIP_APT=1 ;;
        t) TEST_ONLY=1 ;;
        h) sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        :) die "Option -$OPTARG needs a value" ;;
        \?) die "Unknown option -$OPTARG" ;;
    esac
done
[[ -n "$SERVER" ]] || die "Give the server address: -s 192.168.56.10"
[[ "$SERVER" =~ ^[A-Za-z0-9.:-]+$ ]] || die "Invalid server address: $SERVER"
is_safe_name "$PRINTER" || die "Invalid printer name: $PRINTER"
require_root

clear_screen
banner "CUPS CLIENT SETUP" "Server: $SERVER   Printer: $PRINTER"

section "1. Packages"
if ((SKIP_APT || TEST_ONLY)); then
    msg_info "apt-get skipped"
else
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq && apt-get install -y -qq cups cups-client cups-bsd cups-ipp-utils avahi-utils >/dev/null
    msg_ok "Installed cups, cups-client, cups-bsd, cups-ipp-utils, avahi-utils"
fi
cups_running || { systemctl start cups 2>/dev/null || service cups start 2>/dev/null || cupsd; sleep 2; }

section "2. Reaching the server"
if lpstat -h "$SERVER:631" -r >/dev/null 2>&1; then
    msg_ok "IPP port 631 on $SERVER answers"
else
    die "Cannot reach $SERVER:631. Check: ping $SERVER, firewall, 'Port 631' in server cupsd.conf"
fi
section "Printers published by the server (lpstat -h $SERVER -a)"
lpstat -h "$SERVER:631" -a 2>/dev/null | sed 's/^/   /'
if command -v avahi-browse >/dev/null 2>&1; then
    section "Bonjour / mDNS discovery (avahi-browse _ipp._tcp)"
    timeout 6 avahi-browse -rtp _ipp._tcp 2>/dev/null | awk -F';' '/^=/{print "   " $4 "  ->  " $8 ":" $9}' | sort -u || true
fi

add_queue() {   # add_queue NAME URI  (driverless "everywhere", raw as fallback)
    local name=$1 uri=$2
    lpstat -p "$name" >/dev/null 2>&1 && lpadmin -x "$name"
    if lpadmin -p "$name" -E -v "$uri" -m everywhere >/dev/null 2>&1; then
        msg_ok "$(printf '%-18s %s  (driverless IPP Everywhere)' "$name" "$uri")"
    else
        lpadmin -p "$name" -E -v "$uri" >/dev/null 2>&1 || die "Could not create $name"
        msg_ok "$(printf '%-18s %s  (raw queue)' "$name" "$uri")"
    fi
}
add_raw_queue() {
    local name=$1 uri=$2
    lpstat -p "$name" >/dev/null 2>&1 && lpadmin -x "$name"
    lpadmin -p "$name" -E -v "$uri" >/dev/null 2>&1 || die "Could not create $name"
    msg_ok "$(printf '%-18s %s  (raw queue)' "$name" "$uri")"
}

if ((!TEST_ONLY)); then
    section "3. Creating client queues"
    add_queue     Remote-Office-IPP "ipp://${SERVER}:631/printers/${PRINTER}"
    add_raw_queue Remote-Office-LPD "lpd://${SERVER}/${PRINTER}"
    add_queue     Remote-Pool       "ipp://${SERVER}:631/classes/${PRINTER_CLASS}"
fi

section "4. Test prints"
TEST_FILE=$(mktemp /tmp/client-test-XXXX.txt)
trap 'rm -f "$TEST_FILE"' EXIT
cat >"$TEST_FILE" <<EOF
Client test page
Client : $(hostname)  ($(hostname -I 2>/dev/null | awk '{print $1}'))
Server : $SERVER
Time   : $(now_ts)
EOF
for q in Remote-Office-IPP Remote-Office-LPD Remote-Pool; do
    if out=$(lp -d "$q" -t "client-test-$q" "$TEST_FILE" 2>&1); then
        msg_ok "$q: $out"
    else
        msg_err "$q: $out"
    fi
done
# Direct submission without a local queue (lp -h talks IPP to the server)
if out=$(lp -h "$SERVER:631" -d "$PRINTER" -t "client-direct-ipp" "$TEST_FILE" 2>&1); then
    msg_ok "Direct IPP (lp -h): $out"
fi
sleep 3
section "Jobs on the server (lpstat -h $SERVER -W all -o $PRINTER | tail)"
lpstat -h "$SERVER:631" -W all -o "$PRINTER" 2>/dev/null | tail -n 5 | sed 's/^/   /'
msg_info "PDF output on the server: ~/PDF (local users) or /var/spool/cups-pdf/ANONYMOUS (remote)"
