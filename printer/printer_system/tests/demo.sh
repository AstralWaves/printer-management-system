#!/bin/bash
# =============================================================================
#  tests/demo.sh  -  test scenario / live demo that exercises EVERY feature
#
#  Runs Part A checks and modules 1-5 non-interactively, prints what each step
#  proves, and ends with a PASS/FAIL summary table.
#
#  Usage:  sudo ./tests/demo.sh            run straight through
#          sudo ./tests/demo.sh -p         pause after every section (viva mode)
#          sudo ./tests/demo.sh -s 3       run only section 3 (0-9)
# =============================================================================
set -uo pipefail          # no -e: a failing check must not stop the demo
export PS_MODULE="demo"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../lib/common.sh
source "$ROOT/lib/common.sh"

PAUSE=0 ONLY=""
while getopts ":ps:h" opt; do
    case "$opt" in
        p) PAUSE=1 ;;
        s) ONLY=$OPTARG ;;
        h) sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) die "Bad option (use -h)" ;;
    esac
done
require_root
require_cups

M="$ROOT/modules"
Q="$M/01_queue_manager.sh" F="$M/02_file_history.sh" P="$M/03_process_manager.sh"
S="$M/04_scheduler_sim.sh" A="$M/05_access_quota.sh"
WORK=$(mktemp -d /tmp/printer-demo-XXXX)
trap 'rm -rf "$WORK"' EXIT

declare -a RESULTS=()
PASSED=0 FAILED=0
# check "what" CMD...      -> expects success
# check_fail "what" CMD... -> expects failure (validation / denial tests)
check() {
    local what=$1; shift
    if "$@"; then RESULTS+=("$what|$(badge ok PASS)"); PASSED=$((PASSED + 1))
    else RESULTS+=("$what|$(badge bad FAIL)"); FAILED=$((FAILED + 1)); fi
}
check_fail() {
    local what=$1; shift
    if "$@"; then RESULTS+=("$what|$(badge bad "FAIL (was allowed)")"); FAILED=$((FAILED + 1))
    else RESULTS+=("$what|$(badge ok "PASS (correctly refused)")"); PASSED=$((PASSED + 1)); fi
}
run_section() {   # run_section N "Title" function
    [[ -n "$ONLY" && "$ONLY" != "$1" ]] && return 0
    echo
    banner "DEMO $1 - $2" "${4:-}"
    "$3"
    if ((PAUSE)); then pause; fi
}
last_job() { lpstat -W not-completed -o "$1" 2>/dev/null | awk '{print $1}' | sed 's/.*-//' | sort -n | tail -n1; }
wait_printing() {   # wait_printing DEST -> echo id of job being printed
    local id
    for _ in {1..40}; do
        id=$(list_jobs "$1" | awk -F'|' '$5=="processing"{print $1; exit}')
        [[ -n "$id" ]] && { echo "$id"; return 0; }
        sleep 1
    done
    return 1
}

# ----------------------------------------------------------------- test files
make_files() {
    { echo "Operating Systems Lab - print test"; for i in $(seq 1 150); do echo "Line $i: CUPS print server demo"; done; } >"$WORK/report.txt"
    { echo "Short memo"; echo "Two lines only."; } >"$WORK/memo.txt"
    : >"$WORK/empty.txt"
    cp /bin/ls "$WORK/program.bin"
    truncate -s 30M "$WORK/huge.txt"
    cp "$WORK/report.txt" "$WORK/notes.txt"
}

# ----------------------------------------------------------------- sections
sec0() {
    section "Server status (lpstat -t, short)"
    lpstat -r; lpstat -d; lpstat -c
    check "CUPS scheduler running" cups_running
    for p in Office-PDF Lab-Color Library-BW; do check "Printer $p exists" printer_exists "$p"; done
    check "Class $PRINTER_CLASS exists" printer_exists "$PRINTER_CLASS"
    check "cupsd.conf valid (cupsd -t)" bash -c 'cupsd -t >/dev/null 2>&1'
    check "Network listener on port 631" port_listening 631
}
sec1() {
    bash "$ROOT/setup/protocol_test.sh" -c
    check "IPP + LPD protocol tests" bash "$ROOT/setup/protocol_test.sh"
}
sec2() {
    check "Create demo users alice/bob/carol" bash "$A" -D
    check "Apply ACLs + CUPS quotas" bash "$A" -a
    local u; for u in alice bob carol; do bash "$A" -r "$u" >/dev/null; done   # fresh quotas
    bash "$A" -s
}
sec3() {
    make_files
    section "File validation"
    check      "Valid text file accepted"    bash "$F" -v "$WORK/report.txt"
    check_fail "Empty file refused"          bash "$F" -v "$WORK/empty.txt"
    check_fail "Binary program refused"      bash "$F" -v "$WORK/program.bin"
    check_fail "30 MB file refused"          bash "$F" -v "$WORK/huge.txt"
    check_fail "Missing file refused"        bash "$F" -v "$WORK/nope.pdf"
    section "Validated submissions (spool -> lp -> archive -> history)"
    check      "alice prints on Lab-Color"   bash "$F" -s "$WORK/report.txt" -d Lab-Color -u alice -q 40 -t alice-report
    check      "carol prints urgent job"     bash "$F" -s "$WORK/memo.txt"   -d Lab-Color -u carol -q 90 -t carol-urgent
    check      "alice prints to class pool"  bash "$F" -s "$WORK/notes.txt"  -d "$PRINTER_CLASS" -u alice -t pool-job
    check      "bob prints on Library-BW"    bash "$F" -s "$WORK/memo.txt"   -d Library-BW -u bob -t bob-bw
    check      "bob prints on Office-PDF (cups-pdf)" bash "$F" -s "$WORK/memo.txt"  -d Office-PDF -u bob -t bob-pdf
    check_fail "guest bob denied Lab-Color (script layer)" bash "$F" -s "$WORK/memo.txt" -d Lab-Color -u bob
    check_fail "guest bob denied Lab-Color (CUPS ACL)"     lp -U bob -d Lab-Color "$WORK/memo.txt"
    check_fail "bob over quota (8 copies x 3 pages)"       bash "$F" -s "$WORK/report.txt" -d Library-BW -u bob -n 8
}
sec4() {
    section "Queue management"
    local b c
    bash "$F" -s "$WORK/memo.txt" -d Lab-Color -u alice -t queue-a >/dev/null
    bash "$F" -s "$WORK/memo.txt" -d Lab-Color -u alice -t queue-b >/dev/null
    bash "$F" -s "$WORK/memo.txt" -d Lab-Color -u alice -t queue-c >/dev/null
    c=$(last_job Lab-Color); b=$((c - 1))
    bash "$Q" -l
    check "Hold job $c"                    bash "$Q" -H "$c"
    check "Re-prioritise job $b to 95"     bash "$Q" -q "$b:95"
    check "Move job $b to Library-BW"      bash "$Q" -m "$b:Library-BW"
    check_fail "Invalid priority refused"  bash "$Q" -q "$b:500"
    check_fail "Unknown job refused"       bash "$Q" -c 99999
    bash "$Q" -l
    check "Release job $c"                 bash "$Q" -R "$c"
    check "Pause Office-PDF"               bash "$Q" -p Office-PDF
    check "Resume Office-PDF"              bash "$Q" -r Office-PDF
    section "Error simulation"
    check "Simulate 'offline' on Office-PDF"  bash "$Q" -e Office-PDF:offline
    check_fail "Offline printer refuses jobs" bash "$F" -s "$WORK/memo.txt" -d Office-PDF -u alice
    check "Recover Office-PDF"                bash "$Q" -f Office-PDF
    check "Simulate paper jam on Library-BW"  bash "$Q" -e Library-BW:jam
    check "Library-BW is stopped by backend"  bash -c "lpstat -p Library-BW | grep -q disabled"
    check "Recover Library-BW"                bash "$Q" -f Library-BW
}
sec5() {
    section "Process management (job -> processes)"
    lpstat -W not-completed -o Lab-Color >/dev/null
    bash "$F" -s "$WORK/report.txt" -d Lab-Color -u carol -q 100 -t process-demo >/dev/null
    local id
    if id=$(wait_printing Lab-Color); then
        bash "$P" -l
        check "Map job $id to its processes"   bash -c "bash '$P' -j $id | grep -q backend"
        check "Suspend job $id (SIGSTOP)"      bash "$P" -S "$id"
        sleep 1
        bash "$P" -d
        check "Detector reports SUSPENDED"     bash -c "bash '$P' -d | grep -q SUSPENDED"
        check "Resume job $id (SIGCONT)"       bash "$P" -C "$id"
    else
        RESULTS+=("Process demo|$(badge bad "no job reached the printer")"); FAILED=$((FAILED + 1))
    fi
    check_fail "Refuse to signal a non-CUPS PID (1)" bash "$P" -s 1
    check "flock race-condition demo"          bash "$P" -x
}
sec6() {
    check "Scheduler: all algorithms on sample"  bash "$S" -a all -s sample
    check "Scheduler: RR q=3 on real jobs"       bash "$S" -a rr -s history -n 6 -q 3
    check "Scheduler: manual input SRTF"         bash "$S" -a srtf -s "0,7,10;2,4,50;4,1,90;5,4,20"
    check_fail "Scheduler rejects bad input"     bash "$S" -a fcfs -s "0,-3,10"
}
sec7() {
    check "History sync from CUPS"           bash "$F" -y
    check "Search history user=alice"        bash "$F" -f "user=alice"
    check "Search printer+status"            bash "$F" -f "printer=Lab-Color,status=completed"
    local first; first=$(head -n1 "$HISTORY_DB" | cut -d'|' -f1)
    check "Reprint job $first from archive"  bash "$F" -r "$first"
    check "page_log report"                  bash "$F" -P
    check "access_log report"                bash "$F" -A
    check "Cleanup (cron task)"              bash "$F" -c
}
sec8() {
    check "Quota report"                     bash "$A" -Q
    check "Access test alice -> Lab-Color"   bash "$A" -t alice:Lab-Color
    check "Access test bob -> Lab-Color"     bash "$A" -t bob:Lab-Color
    check "Audit log"                        bash "$A" -L
}
sec9() {
    check "Dashboard snapshot"               bash "$M/dashboard.sh" -1
}

clear_screen
banner "CUPS PRINT SUITE - FULL DEMO" "every feature, with PASS/FAIL checks"
run_section 0 "Part A: server, printers, class" sec0
run_section 1 "Part A: network protocols" sec1 "IPP vs LPD vs SMB vs AppSocket"
run_section 2 "Module 5: users, roles, ACLs" sec2
run_section 3 "Module 2: validation + submission" sec3
run_section 4 "Module 1: queue management + errors" sec4
run_section 5 "Module 3: processes + flock" sec5
run_section 6 "Module 4: CPU scheduling" sec6
run_section 7 "Module 2: history, logs, reprint" sec7
run_section 8 "Module 5: quota + audit" sec8
run_section 9 "Dashboard" sec9

echo
banner "DEMO SUMMARY" "$PASSED passed, $FAILED failed"
table_print "Check|Result" "${RESULTS[@]}"
audit "DEMO" "passed=$PASSED failed=$FAILED"
((FAILED == 0))
