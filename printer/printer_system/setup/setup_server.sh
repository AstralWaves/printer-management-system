#!/bin/bash
# =============================================================================
#  setup/setup_server.sh  -  PART A: build the CUPS print server
#
#  What it does (each step prints a check mark):
#    1. installs CUPS, cups-pdf, IPP tools, Avahi (Bonjour) [+ Samba with -s]
#    2. copies this toolkit to /opt/printer_system and creates data folders
#    3. installs the Bash "slowfile" backend (simulated slow printers)
#    4. writes a secured /etc/cups/cupsd.conf (network listener, web admin,
#       custom page_log format, "campus" operation policy)
#    5. enables LPD (cups-lpd on port 515) through a systemd socket
#    6. creates role groups, 3 printers, 1 class, default printer
#    7. applies access rules + quotas (via module 5), cron cleanup, firewall
#
#  Usage:  sudo ./setup/setup_server.sh [-s] [-S] [-h]
#     -s   also configure Samba (SMB printer sharing for Windows clients)
#     -S   skip apt-get (packages already installed / offline)
#     -h   help
# =============================================================================
set -euo pipefail

SRC_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PS_MODULE="setup"
# shellcheck source=../lib/common.sh
source "${SRC_ROOT}/lib/common.sh"

WITH_SAMBA=0
SKIP_APT=0
usage() { sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'; exit 0; }
while getopts ":sSh" opt; do
    case "$opt" in
        s) WITH_SAMBA=1 ;;
        S) SKIP_APT=1 ;;
        h) usage ;;
        \?) die "Unknown option -$OPTARG (use -h)" ;;
    esac
done

require_root
STEP=0
step() { STEP=$((STEP + 1)); section "Step ${STEP}: $*"; }

# If anything fails, say where. (trap on ERR = Bash error handling)
trap 'msg_err "Setup failed at line $LINENO (step ${STEP}). See messages above."' ERR

clear_screen
banner "CUPS PRINT SERVER SETUP" "Part A - server, printers, class, protocols"

# -----------------------------------------------------------------------------
step "Checking operating system"
# shellcheck disable=SC1091
source /etc/os-release
if [[ "${ID:-}" != "ubuntu" && "${ID:-}" != "debian" && "${ID_LIKE:-}" != *debian* ]]; then
    die "This script supports Ubuntu/Debian only (found: ${PRETTY_NAME:-unknown})."
fi
msg_ok "OS: ${PRETTY_NAME}"
HAS_SYSTEMD=0
[[ -d /run/systemd/system ]] && HAS_SYSTEMD=1
((HAS_SYSTEMD)) && msg_ok "systemd detected" || msg_warn "No systemd (WSL/container?) - using 'service' fallback"

# svc ACTION NAME - start/stop/restart/enable a service with or without systemd
svc() {
    local action=$1 name=$2
    if ((HAS_SYSTEMD)); then
        systemctl "$action" "$name"
    elif [[ "$action" == "enable" ]]; then
        return 0
    else
        service "$name" "$action"
    fi
}

# -----------------------------------------------------------------------------
step "Installing packages"
PKGS=(cups cups-client cups-bsd cups-ipp-utils printer-driver-cups-pdf
      poppler-utils file avahi-daemon avahi-utils)
((WITH_SAMBA)) && PKGS+=(samba smbclient)
if ((SKIP_APT)); then
    msg_warn "Skipping apt-get (-S given)"
else
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y -qq "${PKGS[@]}" >/dev/null
    msg_ok "Installed: ${PKGS[*]}"
fi
require_cmd lpadmin lpstat lpinfo cupsd cupsctl

# -----------------------------------------------------------------------------
step "Installing toolkit to ${PS_HOME}"
mkdir -p "$PS_HOME"
if [[ "$SRC_ROOT" != "$PS_HOME" ]]; then
    cp -a "$SRC_ROOT"/. "$PS_HOME"/
    msg_ok "Copied project files from $SRC_ROOT"
fi
PS_ROOT="$PS_HOME"
CONFIG_DIR="${PS_ROOT}/config"
ensure_dirs
chmod +x "$PS_HOME"/printer.sh "$PS_HOME"/modules/*.sh "$PS_HOME"/setup/*.sh "$PS_HOME"/tests/*.sh 2>/dev/null || true
ln -sf "$PS_HOME/printer.sh" /usr/local/bin/printer-suite
msg_ok "Data folders ready: data/ logs/ spool/ archive/ output/ locks/"
msg_ok "Command installed: printer-suite  (-> $PS_HOME/printer.sh)"

# -----------------------------------------------------------------------------
step "Installing the 'slowfile' Bash backend"
install -m 0755 -o root -g root "$PS_HOME/backend/slowfile" /usr/lib/cups/backend/slowfile
CUPS_USER=$(awk '/^User /{print $2}' /etc/cups/cups-files.conf 2>/dev/null || true)
CUPS_USER=${CUPS_USER:-lp}
mkdir -p "$OUTPUT_DIR"/{Lab-Color,Library-BW}
chown -R "$CUPS_USER":lp "$OUTPUT_DIR"
msg_ok "Backend: /usr/lib/cups/backend/slowfile (runs as user '$CUPS_USER')"

# -----------------------------------------------------------------------------
step "Writing a secured /etc/cups/cupsd.conf"
CONF=/etc/cups/cupsd.conf
BACKUP="${CONF}.bak.$(date +%Y%m%d%H%M%S)"
cp -a "$CONF" "$BACKUP"
msg_info "Backup saved: $BACKUP"

# One Limit block is reused by both policies (here-doc into a variable).
read -r -d '' ADMIN_LIMITS <<'EOF' || true
  <Limit CUPS-Add-Modify-Printer CUPS-Delete-Printer CUPS-Add-Modify-Class CUPS-Delete-Class CUPS-Set-Default CUPS-Get-Devices>
    AuthType Default
    Require user @SYSTEM
    Order deny,allow
  </Limit>
  <Limit Pause-Printer Resume-Printer Enable-Printer Disable-Printer Pause-Printer-After-Current-Job Hold-New-Jobs Release-Held-New-Jobs Deactivate-Printer Activate-Printer Restart-Printer Shutdown-Printer Startup-Printer Promote-Job Schedule-Job-After Cancel-Jobs CUPS-Accept-Jobs CUPS-Reject-Jobs>
    AuthType Default
    Require user @SYSTEM
    Order deny,allow
  </Limit>
  <Limit CUPS-Authenticate-Job>
    AuthType Default
    Require user @OWNER @SYSTEM
    Order deny,allow
  </Limit>
  <Limit All>
    Order deny,allow
  </Limit>
EOF

cat >"$CONF" <<EOF
# =====================================================================
#  cupsd.conf - generated by printer_system/setup/setup_server.sh
#  Original file backed up as: ${BACKUP}
# =====================================================================
LogLevel info
MaxLogSize 2m
# Pipe-separated page log so module 2 can parse it with awk -F'|'
PageLogFormat %p|%u|%j|%T|%P|%C|%{job-billing}|%{job-originating-host-name}|%{job-name}|%{media}|%{sides}
ErrorPolicy stop-printer
PreserveJobHistory Yes
PreserveJobFiles 86400
MaxJobs 500
MaxJobsPerUser 50

# ---- Network listener: all interfaces on 631 (IPP) + local socket -------
Port 631
Listen /run/cups/cups.sock
ServerAlias *

# ---- Sharing / Bonjour (mDNS-SD) ----------------------------------------
Browsing On
BrowseLocalProtocols dnssd
DefaultShared Yes
WebInterface Yes
DefaultAuthType Basic

# ---- Who may connect: only this machine and the local subnet (@LOCAL) ---
<Location />
  Order allow,deny
  Allow localhost
  Allow @LOCAL
</Location>
# Web admin: reachable from the LAN, but always needs a SystemGroup login
<Location /admin>
  AuthType Default
  Require user @SYSTEM
  Order allow,deny
  Allow localhost
  Allow @LOCAL
</Location>
<Location /admin/conf>
  AuthType Default
  Require user @SYSTEM
  Order allow,deny
  Allow localhost
</Location>
<Location /admin/log>
  AuthType Default
  Require user @SYSTEM
  Order allow,deny
  Allow localhost
</Location>

# ---- Default policy: users manage their own jobs, admins manage all -----
<Policy default>
  JobPrivateAccess default
  JobPrivateValues default
  SubscriptionPrivateAccess default
  SubscriptionPrivateValues default
  <Limit Create-Job Print-Job Print-URI Validate-Job>
    Order deny,allow
  </Limit>
  <Limit Send-Document Send-URI Hold-Job Release-Job Restart-Job Purge-Jobs Set-Job-Attributes Create-Job-Subscription Renew-Subscription Cancel-Subscription Get-Notifications Reprocess-Job Cancel-Current-Job Suspend-Current-Job Resume-Job Cancel-My-Jobs Close-Job CUPS-Move-Job CUPS-Get-Document Cancel-Job>
    Require user @OWNER @SYSTEM
    Order deny,allow
  </Limit>
${ADMIN_LIMITS}
</Policy>

# ---- "campus" policy (used by Lab-Color): job details are private and
#      only admins may hold/release/move jobs - users may only cancel.
<Policy campus>
  JobPrivateAccess @OWNER @SYSTEM
  JobPrivateValues all
  SubscriptionPrivateAccess default
  SubscriptionPrivateValues default
  <Limit Create-Job Print-Job Print-URI Validate-Job>
    Order deny,allow
  </Limit>
  <Limit Send-Document Send-URI Close-Job Create-Job-Subscription Renew-Subscription Cancel-Subscription Get-Notifications Cancel-Job Cancel-My-Jobs CUPS-Get-Document>
    Require user @OWNER @SYSTEM
    Order deny,allow
  </Limit>
  <Limit Hold-Job Release-Job Restart-Job Purge-Jobs Set-Job-Attributes Reprocess-Job Cancel-Current-Job Suspend-Current-Job Resume-Job CUPS-Move-Job>
    Require user @SYSTEM
    Order deny,allow
  </Limit>
${ADMIN_LIMITS}
</Policy>
EOF

if cupsd -t -c "$CONF" >/dev/null 2>&1; then
    msg_ok "cupsd.conf syntax OK (cupsd -t)"
else
    cupsd -t -c "$CONF" || true
    cp -a "$BACKUP" "$CONF"
    die "Generated cupsd.conf is invalid - original restored."
fi

# Members of the printadmin group may use the web admin (SystemGroup).
if ! grep -qE '^SystemGroup .*printadmin' /etc/cups/cups-files.conf; then
    sed -i -E 's/^(SystemGroup .*)$/\1 printadmin/' /etc/cups/cups-files.conf
    msg_ok "Added 'printadmin' to SystemGroup in cups-files.conf"
fi

# -----------------------------------------------------------------------------
step "Creating role groups"
for role in admin staff guest; do
    g=${ROLE_GROUP[$role]}
    getent group "$g" >/dev/null || groupadd "$g"
    msg_ok "Group $g  (role: $role)"
done
ADMIN_USER=$(acting_user)
if [[ "$ADMIN_USER" != "root" ]] && user_exists "$ADMIN_USER"; then
    usermod -aG "${ROLE_GROUP[admin]},lpadmin" "$ADMIN_USER"
    # shellcheck source=../lib/quota.sh
    source "$PS_ROOT/lib/quota.sh"
    set_role "$ADMIN_USER" admin
    msg_ok "User '$ADMIN_USER' is now a print admin (log out/in to refresh groups)"
fi

# -----------------------------------------------------------------------------
step "Enabling LPD (cups-lpd on TCP 515)"
if ((HAS_SYSTEMD)) && [[ -x /usr/lib/cups/daemon/cups-lpd ]]; then
    cat >/etc/systemd/system/cups-lpd.socket <<'EOF'
[Unit]
Description=CUPS LPD server socket (RFC 1179, port 515)
[Socket]
ListenStream=515
Accept=true
[Install]
WantedBy=sockets.target
EOF
    cat >/etc/systemd/system/cups-lpd@.service <<'EOF'
[Unit]
Description=CUPS LPD server connection
[Service]
ExecStart=-/usr/lib/cups/daemon/cups-lpd -o document-format=application/octet-stream
StandardInput=socket
User=lp
EOF
    systemctl daemon-reload
    systemctl enable --now cups-lpd.socket >/dev/null 2>&1
    msg_ok "cups-lpd.socket listening on 515"
else
    msg_warn "systemd or cups-lpd not available - LPD skipped (IPP still works)"
fi

# -----------------------------------------------------------------------------
step "Restarting CUPS and Avahi"
svc enable cups >/dev/null 2>&1 || true
svc restart cups >/dev/null 2>&1 || { pgrep -x cupsd >/dev/null || cupsd; }
for _ in {1..20}; do cups_running && break; sleep 0.5; done
cups_running || die "CUPS did not start. Check: journalctl -u cups"
msg_ok "CUPS scheduler is running"
if svc restart avahi-daemon >/dev/null 2>&1; then
    svc enable avahi-daemon >/dev/null 2>&1 || true
    msg_ok "Avahi (Bonjour/mDNS) running - printers are advertised on the LAN"
else
    msg_warn "Avahi not running - Bonjour discovery unavailable"
fi

# -----------------------------------------------------------------------------
step "Creating printers from config/printers.conf"
# pick_driver HINT -> first matching model from "lpinfo -m"
MODELS=$(lpinfo -m 2>/dev/null || true)
pick_driver() { grep -F -- "$1" <<<"$MODELS" | head -n1 | awk '{print $1}'; }

declare -a CREATED=()
while IFS='|' read -r name uri hint location desc opts; do
    [[ -z "$name" || "$name" == \#* ]] && continue
    uri=${uri//@OUTPUT@/$OUTPUT_DIR}
    model=$(pick_driver "$hint")
    args=(-p "$name" -E -v "$uri" -L "$location" -D "$desc" -o printer-is-shared=true)
    if [[ -n "$model" ]]; then args+=(-m "$model"); else msg_warn "$name: driver '$hint' not found, using raw queue"; fi
    IFS=',' read -r -a optlist <<<"$opts"
    for o in "${optlist[@]}"; do [[ -n "$o" ]] && args+=(-o "$o"); done
    lpstat -p "$name" >/dev/null 2>&1 && lpadmin -x "$name"
    # CUPS 2.4 prints a "drivers are deprecated" notice; it is harmless.
    if ! out=$(lpadmin "${args[@]}" 2>&1); then die "lpadmin failed for $name: $out"; fi
    grep -vi 'deprecated' <<<"$out" || true
    cupsenable "$name"; cupsaccept "$name"
    CREATED+=("$name")
    msg_ok "$(printf '%-11s %-42s %s' "$name" "$uri" "${model:-raw}")"
done <"$CONFIG_DIR/printers.conf"

lpadmin -p Lab-Color -o printer-op-policy=campus
msg_ok "Lab-Color uses the 'campus' operation policy"
lpadmin -d "$DEFAULT_PRINTER"
msg_ok "Default printer: $DEFAULT_PRINTER"

# -----------------------------------------------------------------------------
step "Creating printer class '${PRINTER_CLASS}' (load-balanced pool)"
lpstat -c "$PRINTER_CLASS" >/dev/null 2>&1 && lpadmin -x "$PRINTER_CLASS"
for m in "${CLASS_MEMBERS[@]}"; do lpadmin -p "$m" -c "$PRINTER_CLASS"; done
cupsenable "$PRINTER_CLASS"; cupsaccept "$PRINTER_CLASS"
lpadmin -p "$PRINTER_CLASS" -o printer-is-shared=true
msg_ok "$PRINTER_CLASS = ${CLASS_MEMBERS[*]}  (jobs go to the first free member)"

# -----------------------------------------------------------------------------
step "Applying access rules and CUPS quotas (module 5)"
PS_ROOT="$PS_HOME" bash "$PS_HOME/modules/05_access_quota.sh" -a || msg_warn "Module 5 could not apply rules"

# -----------------------------------------------------------------------------
if ((WITH_SAMBA)); then
    step "Sharing printers over SMB (Samba)"
    SMB=/etc/samba/smb.conf
    if ! grep -q '^\[printers\]' "$SMB"; then
        cat >>"$SMB" <<'EOF'

# >>> printer_system >>>
[printers]
   comment = CUPS printers (printer_system)
   path = /var/spool/samba
   printable = yes
   guest ok = yes
   browseable = yes
# <<< printer_system <<<
EOF
    fi
    mkdir -p /var/spool/samba && chmod 1777 /var/spool/samba
    testparm -s >/dev/null 2>&1 && msg_ok "smb.conf valid (testparm)"
    svc restart smbd >/dev/null 2>&1 && msg_ok "smbd restarted - printers shared as //$(hostname)/<printer>"
fi

# -----------------------------------------------------------------------------
step "Firewall, cron cleanup"
if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
    ufw allow 631/tcp >/dev/null; ufw allow 515/tcp >/dev/null; ufw allow 5353/udp >/dev/null
    ((WITH_SAMBA)) && ufw allow samba >/dev/null
    msg_ok "ufw: opened 631/tcp (IPP), 515/tcp (LPD), 5353/udp (mDNS)"
else
    msg_info "ufw not active - no firewall changes"
fi
cat >/etc/cron.d/printer_system <<EOF
# printer_system: nightly cleanup of spool/archive/output (module 2)
0 2 * * * root PS_HOME=$PS_HOME $PS_HOME/modules/02_file_history.sh -c >/dev/null 2>&1
EOF
msg_ok "Cron job: /etc/cron.d/printer_system (02:00 daily auto-cleanup)"

# -----------------------------------------------------------------------------
step "Verification"
rows=()
for p in "${CREATED[@]}" "$PRINTER_CLASS"; do
    uri=$(lpstat -v "$p" 2>/dev/null | awk '{print $NF}')
    [[ "$p" == "$PRINTER_CLASS" ]] && uri="class -> ${CLASS_MEMBERS[*]}"
    rows+=("$p|$(status_dot "$(printer_state "$p")")|$(printer_accepting "$p")|$uri")
done
table_print "Destination|State|Accepting|Device URI" "${rows[@]}"
IP=$(hostname -I 2>/dev/null | awk '{print $1}')
echo
msg_ok "Server ready."
msg_info "Web admin : http://${IP:-localhost}:631/admin   (login with a printadmin/lpadmin user)"
msg_info "Client    : sudo ./setup/setup_client.sh -s ${IP:-<server-ip>}"
msg_info "Protocols : sudo ./setup/protocol_test.sh"
msg_info "Main menu : sudo printer-suite"
log_msg INFO "setup_server completed"
audit "setup" "server configured; printers: ${CREATED[*]}"
trap - ERR
