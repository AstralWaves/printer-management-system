# Step-by-Step Setup Guide

Tested on **Ubuntu 24.04 LTS** with CUPS 2.4. It also works on Ubuntu 22.04 and Debian 12.
You need two virtual machines (VirtualBox or VMware): a **server** and a **client**.
One VM is enough if you skip section 3 (client).

---

## 0. Network for the VMs (VirtualBox)

| VM | Adapter 1 | Adapter 2 |
|---|---|---|
| print-server | NAT (internet for apt) | Host-only `vboxnet0` (e.g. 192.168.56.10) |
| print-client | NAT | Host-only `vboxnet0` (e.g. 192.168.56.11) |

On each VM, check the host-only address:

```bash
hostname -I            # expected: 10.0.2.15 192.168.56.10   (server)
ping -c2 192.168.56.11 # from the server to the client: 0% packet loss
```

> `@LOCAL` in cupsd.conf allows every subnet the server has an interface on, so the
> host-only network is accepted automatically.

---

## 1. Server setup (Part A)

```bash
# copy/unzip the project anywhere, e.g. ~/printer_system
cd ~/printer_system
chmod +x printer.sh modules/*.sh setup/*.sh tests/*.sh backend/slowfile
sudo ./setup/setup_server.sh          # add -s to also share printers with Samba
```

Expected output (shortened):

```
── Step 1: Checking operating system
✔ OS: Ubuntu 24.04.x LTS
✔ systemd detected
── Step 2: Installing packages
✔ Installed: cups cups-client cups-bsd cups-ipp-utils printer-driver-cups-pdf ...
── Step 5: Writing a secured /etc/cups/cupsd.conf
ℹ Backup saved: /etc/cups/cupsd.conf.bak.2026...
✔ cupsd.conf syntax OK (cupsd -t)
── Step 7: Enabling LPD (cups-lpd on TCP 515)
✔ cups-lpd.socket listening on 515
── Step 9: Creating printers from config/printers.conf
✔ Office-PDF  cups-pdf:/                                    lsb/usr/cups-pdf/CUPS-PDF_opt.ppd
✔ Lab-Color   slowfile:/opt/printer_system/output/Lab-Color?delay=25   drv:///sample.drv/generic.ppd
✔ Library-BW  slowfile:/opt/printer_system/output/Library-BW?delay=10  drv:///sample.drv/generpcl.ppd
── Step 10: Creating printer class 'Campus-Pool' (load-balanced pool)
✔ Campus-Pool = Lab-Color Library-BW
── Step 13: Verification
┌─────────────┬────────┬───────────┬─────────────────────────────────────────────────────────┐
│ Destination │ State  │ Accepting │ Device URI                                              │
├─────────────┼────────┼───────────┼─────────────────────────────────────────────────────────┤
│ Office-PDF  │ ● idle │ yes       │ cups-pdf:/                                              │
│ Lab-Color   │ ● idle │ yes       │ slowfile:/opt/printer_system/output/Lab-Color?delay=25  │
│ Library-BW  │ ● idle │ yes       │ slowfile:/opt/printer_system/output/Library-BW?delay=10 │
│ Campus-Pool │ ● idle │ yes       │ class -> Lab-Color Library-BW                           │
└─────────────┴────────┴───────────┴─────────────────────────────────────────────────────────┘
✔ Server ready.
```

> A line such as `lpadmin: Printer drivers are deprecated...` is a normal CUPS 2.4 notice.

**Log out and back in** (or reboot) so that your user's new groups (`printadmin`, `lpadmin`) take effect.

### Verify the server

| Command | Expected |
|---|---|
| `systemctl is-active cups` | `active` |
| `lpstat -r` | `scheduler is running` |
| `lpstat -v` | 3 printers + `Campus-Pool` with their URIs |
| `lpstat -c` | `members of class Campus-Pool: Lab-Color Library-BW` |
| `lpstat -d` | `system default destination: Office-PDF` |
| `ss -ltn \| grep -E ':631\|:515'` | `0.0.0.0:631` and `*:515` LISTEN |
| `sudo cupsd -t` | `"/etc/cups/cupsd.conf" is OK.` |
| `systemctl status cups-lpd.socket` | `active (listening)` |
| `avahi-browse -rt _ipp._tcp` | the three printers advertised |
| `echo hello \| lp -d Office-PDF` | `request id is Office-PDF-1 (1 file(s))`, a PDF appears in `~/PDF/` |
| `echo hi \| lp -d Lab-Color` then `lpstat -p Lab-Color` | `now printing Lab-Color-2` … then idle after ~25 s |
| `ls /opt/printer_system/output/Lab-Color/` | `job-2-<user>.prn` |
| Browser on the host: `http://192.168.56.10:631` | CUPS web page; **Administration** asks for a login from the `printadmin`/`lpadmin` group |

### Protocol tests

```bash
sudo ./setup/protocol_test.sh          # add -j for the AppSocket/9100 test (uses netcat)
```

Expected result table:

```
┌───────────┬───────────────────────────────────┬─────────────────┐
│ Protocol  │ Test                              │ Result          │
├───────────┼───────────────────────────────────┼─────────────────┤
│ IPP       │ Get-Printer-Attributes (ipptool)  │ ● PASS          │
│ IPP       │ Print job via lp -h localhost:631 │ ● PASS (job 5)  │
│ LPD       │ LPR client queue -> cups-lpd:515  │ ● PASS          │
│ SMB       │ smbclient -L localhost            │ ● not installed │   (PASS with setup -s)
│ AppSocket │ socket://localhost:9100 -> nc     │ ● use -j        │
│ mDNS      │ avahi-browse _ipp._tcp            │ ● 3 advert(s)   │
└───────────┴───────────────────────────────────┴─────────────────┘
```

---

## 2. Start the toolkit

```bash
sudo printer-suite        # same as: sudo /opt/printer_system/printer.sh
```

```
╔══════════════════════════════════════════════════════════════╗
║              CUPS PRINT SERVER MANAGEMENT SUITE              ║
╚══════════════════════════════════════════════════════════════╝
  1) Smart Print Queue Management       4) CPU Scheduling Simulator
  2) File Management & Job History      5) User Access Control & Quota
  3) Process Management System          d) Live Dashboard
  s) Server tools (Part A)              0) Exit
```

Create the demo users first: **5 → 5** (alice = staff, bob = guest, carol = admin).

---

## 3. Client setup (second VM)

Copy the project to the client too (it only uses `setup/setup_client.sh` and `lib/common.sh`).

```bash
sudo ./setup/setup_client.sh -s 192.168.56.10
```

Expected output (shortened):

```
✔ IPP port 631 on 192.168.56.10 answers
── Printers published by the server (lpstat -h 192.168.56.10 -a)
   Campus-Pool accepting requests since ...
   Lab-Color accepting requests since ...
── 3. Creating client queues
✔ Remote-Office-IPP  ipp://192.168.56.10:631/printers/Office-PDF  (driverless IPP Everywhere)
✔ Remote-Office-LPD  lpd://192.168.56.10/Office-PDF  (raw queue)
✔ Remote-Pool        ipp://192.168.56.10:631/classes/Campus-Pool  (driverless IPP Everywhere)
── 4. Test prints
✔ Remote-Office-IPP: request id is Remote-Office-IPP-1 (1 file(s))
✔ Remote-Office-LPD: request id is Remote-Office-LPD-2 (1 file(s))
✔ Remote-Pool: request id is Remote-Pool-3 (1 file(s))
✔ Direct IPP (lp -h): request id is Office-PDF-14 (1 file(s))
```

Check it on the **server**:

```bash
lpstat -W completed -o | tail          # jobs from the client's host name/IP
sudo /opt/printer_system/modules/02_file_history.sh -A   # access_log: client host appears
ls /var/spool/cups-pdf/ANONYMOUS/      # PDFs of remote jobs (cups-pdf)
```

Remote jobs arrive as anonymous users, so cups-pdf stores them in `/var/spool/cups-pdf/ANONYMOUS/`.

---

## 4. Run the full test scenario

```bash
sudo /opt/printer_system/tests/demo.sh        # about 3-4 minutes
sudo /opt/printer_system/tests/demo.sh -p     # pauses after each section (viva)
sudo /opt/printer_system/tests/demo.sh -s 5   # only section 5 (processes)
```

The run ends with a summary such as `59 passed, 0 failed`.

---

## 5. Static check (shellcheck)

```bash
sudo apt install shellcheck
cd ~/printer_system
shellcheck -x printer.sh lib/*.sh modules/*.sh setup/*.sh tests/*.sh backend/slowfile
# no output = clean
```

---

## 6. Troubleshooting

| Problem | Fix |
|---|---|
| `CUPS scheduler is not running` | `sudo systemctl restart cups`, then check `journalctl -u cups -n 30` |
| Client: `Cannot reach SERVER:631` | ping the server; `sudo ufw allow 631/tcp`; check that `Port 631` is in `/etc/cups/cupsd.conf` |
| `lp: Not allowed to print.` | The CUPS ACL denies that user. Check with module 5 → 1 and assign a role (5 → 3). |
| Lab-Color stays `disabled` | It was stopped by a simulated jam or error. Use module 1 → 14 (recover). |
| Web admin login fails | Your user must be in `lpadmin` or `printadmin`. Log out and back in after setup. |
| LPD test: port closed | `sudo systemctl enable --now cups-lpd.socket` |
| Restore the original CUPS config | `sudo cp /etc/cups/cupsd.conf.bak.<date> /etc/cups/cupsd.conf && sudo systemctl restart cups` |
| Remove everything | `for p in Office-PDF Lab-Color Library-BW Campus-Pool; do sudo lpadmin -x $p; done; sudo rm -rf /opt/printer_system /etc/cron.d/printer_system /usr/local/bin/printer-suite` |
