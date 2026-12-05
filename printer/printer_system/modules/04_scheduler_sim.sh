#!/bin/bash
# =============================================================================
#  modules/04_scheduler_sim.sh  -  MODULE 4: CPU Scheduling Simulator
#
#  Treats print jobs as processes:  arrival time = submit time,
#  burst time = pages (1 page = 1 time unit), priority = CUPS job priority.
#  Algorithms: FCFS, SJF (non-preemptive), SRTF (preemptive SJF),
#              Priority (non-preemptive, HIGHER number = more urgent, like CUPS),
#              Round Robin (time quantum q).
#  Output: text Gantt chart, per-job CT/TAT/WT/RT, averages, comparison table.
#
#    TAT (turnaround) = completion - arrival
#    WT  (waiting)    = turnaround - burst
#    RT  (response)   = first time on CPU - arrival
#
#  CLI usage:
#    04_scheduler_sim.sh -a fcfs|sjf|srtf|prio|rr|all [-s sample|history|"A,B,P;A,B,P;..."] [-q 2] [-n 6]
#      -s sample  : textbook data set (default)
#      -s history : last N real jobs from data/job_history.db (-n N)
#      -s "0,5,1;1,3,3;2,8,2" : manual list  arrival,burst,priority ; ...
#    (no option) interactive menu
# =============================================================================
set -euo pipefail
export PS_MODULE="scheduler"
# shellcheck source=../lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/common.sh"

# ---- the workload -----------------------------------------------------------
declare -a NAME=() AT=() BT=() PR=()
# ---- results of the last run -----------------------------------------------
declare -a ST=() CT=() G_NAME=() G_START=() G_END=()
QUANTUM=2
SRC_DESC=""

N() { echo "${#NAME[@]}"; }

load_sample() {
    NAME=(J1 J2 J3 J4 J5); AT=(0 1 2 3 4); BT=(8 4 9 5 2); PR=(20 60 10 80 40)
    SRC_DESC="textbook sample"
}

# load_manual "0,5,1;1,3,3;..."
load_manual() {
    local spec=$1 item i=0 a b p
    NAME=(); AT=(); BT=(); PR=()
    IFS=';' read -r -a items <<<"$spec"
    for item in "${items[@]}"; do
        [[ -z "$item" ]] && continue
        IFS=',' read -r a b p <<<"$item"
        p=${p:-50}
        is_int "$a" && is_pos_int "$b" && in_range "$p" 1 100 \
            || die "Bad job '$item' - use arrival,burst,priority (burst>0, priority 1-100)"
        i=$((i + 1)); NAME+=("P$i"); AT+=("$a"); BT+=("$b"); PR+=("$p")
    done
    (($(N) > 0)) || die "No jobs given"
    (($(N) <= 15)) || die "At most 15 jobs"
    SRC_DESC="manual input"
}

# load_history N : last N jobs of job_history.db
#   arrival = seconds since the first of them (compressed to 0..30 if large)
#   burst   = pages x copies, priority = field 10 (default 50)
load_history() {
    local n=${1:-6} id dt pages copies prio t0="" t span
    NAME=(); AT=(); BT=(); PR=()
    [[ -s "$HISTORY_DB" ]] || die "No job history yet - print some jobs first (module 2 or tests/demo.sh)"
    local -a raw=()
    while IFS='|' read -r id dt _ _ _ pages copies _ _ prio; do
        t=$(date -d "$dt" +%s 2>/dev/null) || continue
        [[ -z "$t0" ]] && t0=$t
        raw+=("$((t - t0))")
        NAME+=("#$id"); BT+=("$((pages * copies))"); PR+=("${prio:-50}")
    done < <(tail -n "$n" "$HISTORY_DB")
    span=${raw[-1]:-0}
    for t in "${raw[@]}"; do
        if ((span > 30)); then AT+=("$((t * 30 / span))"); else AT+=("$t"); fi
    done
    local note=""
    ((span > 30)) && note=", scaled to 0-30"
    SRC_DESC="last $(N) real print jobs (arrival in s${note}, burst = pages)"
}

show_workload() {
    local -a rows=()
    local i
    for ((i = 0; i < $(N); i++)); do rows+=("${NAME[i]}|${AT[i]}|${BT[i]}|${PR[i]}"); done
    section "Workload: $SRC_DESC"
    table_print "Job|Arrival|Burst (pages)|Priority" "${rows[@]}"
}

# ---- helpers ----------------------------------------------------------------
reset_run() {
    ST=(); CT=(); G_NAME=(); G_START=(); G_END=()
    local i
    for ((i = 0; i < $(N); i++)); do ST[i]=-1; CT[i]=0; done
}
# add_seg NAME START END  (merges with the previous segment when possible)
add_seg() {
    local k=$((${#G_NAME[@]} - 1))
    if ((k >= 0)) && [[ "${G_NAME[k]}" == "$1" ]] && ((G_END[k] == $2)); then
        G_END[k]=$3
    else
        G_NAME+=("$1"); G_START+=("$2"); G_END+=("$3")
    fi
}
arrival_order() {  # indices sorted by arrival, then index
    local i
    for ((i = 0; i < $(N); i++)); do echo "${AT[i]} $i"; done | sort -n -k1,1 -k2,2 | awk '{print $2}'
}
# Bash uses dynamic scoping: next_arrival sees the caller's local FIN array.
next_arrival() {  # smallest arrival among unfinished jobs (FIN array)
    local i best=-1
    for ((i = 0; i < $(N); i++)); do
        ((FIN[i])) && continue
        if ((best < 0 || AT[i] < best)); then best=${AT[i]}; fi
    done
    echo "$best"
}

# ---- algorithms -------------------------------------------------------------
run_fcfs() {
    reset_run
    local t=0 i
    for i in $(arrival_order); do
        if ((t < AT[i])); then add_seg idle "$t" "${AT[i]}"; t=${AT[i]}; fi
        ST[i]=$t; add_seg "${NAME[i]}" "$t" $((t + BT[i])); t=$((t + BT[i])); CT[i]=$t
    done
}

# Non-preemptive "pick the best ready job" used by SJF and Priority.
run_nonpreemptive() {  # $1 = sjf | prio
    reset_run
    local mode=$1 t=0 done=0 i best na
    local -a FIN=()
    for ((i = 0; i < $(N); i++)); do FIN[i]=0; done
    while ((done < $(N))); do
        best=-1
        for ((i = 0; i < $(N); i++)); do
            ((FIN[i] == 0 && AT[i] <= t)) || continue
            if ((best < 0)); then best=$i; continue; fi
            if [[ "$mode" == sjf ]]; then
                if ((BT[i] < BT[best] || (BT[i] == BT[best] && AT[i] < AT[best]))); then best=$i; fi
            else
                if ((PR[i] > PR[best] || (PR[i] == PR[best] && AT[i] < AT[best]))); then best=$i; fi
            fi
        done
        if ((best < 0)); then          # CPU idle until the next arrival
            na=$(next_arrival)
            add_seg idle "$t" "$na"; t=$na; continue
        fi
        ST[best]=$t; add_seg "${NAME[best]}" "$t" $((t + BT[best]))
        t=$((t + BT[best])); CT[best]=$t; FIN[best]=1; done=$((done + 1))
    done
}

run_srtf() {
    reset_run
    local t=0 done=0 i best
    local -a REM=() FIN=()
    for ((i = 0; i < $(N); i++)); do REM[i]=${BT[i]}; FIN[i]=0; done
    while ((done < $(N))); do
        best=-1
        for ((i = 0; i < $(N); i++)); do
            ((FIN[i] == 0 && AT[i] <= t)) || continue
            if ((best < 0 || REM[i] < REM[best] || (REM[i] == REM[best] && AT[i] < AT[best]))); then best=$i; fi
        done
        if ((best < 0)); then
            local na; na=$(next_arrival)
            add_seg idle "$t" "$na"; t=$na; continue
        fi
        ((ST[best] < 0)) && ST[best]=$t
        add_seg "${NAME[best]}" "$t" $((t + 1))      # run for one time unit
        t=$((t + 1)); REM[best]=$((REM[best] - 1))
        if ((REM[best] == 0)); then FIN[best]=1; CT[best]=$t; done=$((done + 1)); fi
    done
}

run_rr() {
    reset_run
    local q=$QUANTUM t=0 done=0 i run
    local -a REM=() ADDED=() QUEUE=() ORDER=()
    mapfile -t ORDER < <(arrival_order)
    for ((i = 0; i < $(N); i++)); do REM[i]=${BT[i]}; ADDED[i]=0; done
    enqueue_arrived() {   # put every job that has arrived by time t in the queue
        local j
        for j in "${ORDER[@]}"; do
            if ((ADDED[j] == 0 && AT[j] <= t)); then QUEUE+=("$j"); ADDED[j]=1; fi
        done
    }
    enqueue_arrived
    while ((done < $(N))); do
        if ((${#QUEUE[@]} == 0)); then
            local na=-1 j
            for j in "${ORDER[@]}"; do ((ADDED[j] == 0)) && { na=${AT[j]}; break; }; done
            add_seg idle "$t" "$na"; t=$na; enqueue_arrived; continue
        fi
        i=${QUEUE[0]}; QUEUE=("${QUEUE[@]:1}")
        run=$q; ((REM[i] < q)) && run=${REM[i]}
        ((ST[i] < 0)) && ST[i]=$t
        add_seg "${NAME[i]}" "$t" $((t + run))
        t=$((t + run)); REM[i]=$((REM[i] - run))
        enqueue_arrived                  # new arrivals go before the preempted job
        if ((REM[i] > 0)); then QUEUE+=("$i"); else CT[i]=$t; done=$((done + 1)); fi
    done
}

run_algo() {
    case "$1" in
        fcfs) run_fcfs ;;
        sjf)  run_nonpreemptive sjf ;;
        srtf) run_srtf ;;
        prio) run_nonpreemptive prio ;;
        rr)   run_rr ;;
        *) die "Unknown algorithm '$1' (fcfs|sjf|srtf|prio|rr|all)" ;;
    esac
}
algo_title() {
    case "$1" in
        fcfs) echo "FCFS - First Come First Served" ;;
        sjf)  echo "SJF - Shortest Job First (non-preemptive)" ;;
        srtf) echo "SRTF - Shortest Remaining Time First (preemptive)" ;;
        prio) echo "Priority (non-preemptive, higher number first)" ;;
        rr)   echo "Round Robin (quantum = $QUANTUM)" ;;
    esac
}

# ---- output -----------------------------------------------------------------
PALETTE=()
gantt() {
    PALETTE=("$C_GREEN" "$C_CYAN" "$C_YELLOW" "$C_MAGENTA" "$C_BLUE" "$C_RED")
    local total=${G_END[-1]} scale k w name top="" mid="" bot="" times="" col label idx i
    scale=$((60 / (total > 0 ? total : 1))); ((scale < 1)) && scale=1; ((scale > 4)) && scale=4
    for ((k = 0; k < ${#G_NAME[@]}; k++)); do
        name=${G_NAME[k]}
        w=$(((G_END[k] - G_START[k]) * scale)); ((w < ${#name} + 2)) && w=$((${#name} + 2))
        if [[ "$name" == idle ]]; then col=$C_DIM; else
            idx=0; for ((i = 0; i < $(N); i++)); do [[ "${NAME[i]}" == "$name" ]] && idx=$i; done
            col=${PALETTE[idx % ${#PALETTE[@]}]}
        fi
        top+="$( ((k == 0)) && echo "$B_TL" || echo "$B_TM")$(_repeat "$B_H" "$w")"
        bot+="$( ((k == 0)) && echo "$B_BL" || echo "$B_BM")$(_repeat "$B_H" "$w")"
        local lp=$(((w - ${#name}) / 2))
        mid+="${B_V}$(printf '%*s' "$lp" '')${col}${C_BOLD}${name}${C_RESET}$(printf '%*s' $((w - ${#name} - lp)) '')"
        # time label at the left edge of this segment
        label=${G_START[k]}
        times+=$(printf '%-*s' $((w + 1)) "$label")
    done
    printf '  %s%s\n  %s%s\n  %s%s\n  %s%s\n' "$top" "$B_TR" "$mid" "$B_V" "$bot" "$B_BR" "$times" "$total"
}

# compute_metrics -> sets AVG_WT AVG_TAT AVG_RT SWITCHES and fills METRIC_ROWS
compute_metrics() {
    local i tat wt rt sw=0 sum_wt=0 sum_tat=0 sum_rt=0 k
    METRIC_ROWS=()
    for ((i = 0; i < $(N); i++)); do
        tat=$((CT[i] - AT[i])); wt=$((tat - BT[i])); rt=$((ST[i] - AT[i]))
        sum_wt=$((sum_wt + wt)); sum_tat=$((sum_tat + tat)); sum_rt=$((sum_rt + rt))
        METRIC_ROWS+=("${NAME[i]}|${AT[i]}|${BT[i]}|${PR[i]}|${ST[i]}|${CT[i]}|$tat|$wt|$rt")
    done
    for ((k = 1; k < ${#G_NAME[@]}; k++)); do
        [[ "${G_NAME[k]}" != idle && "${G_NAME[k - 1]}" != idle ]] && sw=$((sw + 1))
    done
    AVG_WT=$(awk -v s="$sum_wt" -v n="$(N)" 'BEGIN{printf "%.2f", s/n}')
    AVG_TAT=$(awk -v s="$sum_tat" -v n="$(N)" 'BEGIN{printf "%.2f", s/n}')
    AVG_RT=$(awk -v s="$sum_rt" -v n="$(N)" 'BEGIN{printf "%.2f", s/n}')
    SWITCHES=$sw
    return 0
}

report() {  # report ALGO
    run_algo "$1"
    compute_metrics
    section "$(algo_title "$1")"
    gantt
    table_print "Job|Arrival|Burst|Prio|Start|Complete|Turnaround|Waiting|Response" \
        "${METRIC_ROWS[@]}" \
        "${C_BOLD}Average${C_RESET}|||||${C_BOLD}-${C_RESET}|${C_BOLD}${AVG_TAT}${C_RESET}|${C_BOLD}${AVG_WT}${C_RESET}|${C_BOLD}${AVG_RT}${C_RESET}"
    msg_info "Context switches: $SWITCHES"
}

compare_all() {
    local a best="" best_wt="" w
    local -a rows=() names=() wts=()
    for a in fcfs sjf srtf prio rr; do
        run_algo "$a"; compute_metrics
        rows+=("$(algo_title "$a")|$AVG_WT|$AVG_TAT|$AVG_RT|$SWITCHES")
        names+=("$a"); wts+=("$AVG_WT")
        if [[ -z "$best_wt" ]] || awk -v x="$AVG_WT" -v y="$best_wt" 'BEGIN{exit !(x<y)}'; then
            best_wt=$AVG_WT; best=$(algo_title "$a")
        fi
    done
    section "Comparison of all algorithms (same workload)"
    local -a colored=()
    for w in "${rows[@]}"; do
        if [[ "$w" == "$best|"* ]]; then colored+=("${C_GREEN}${w//|/${C_RESET}|${C_GREEN}}${C_RESET}"); else colored+=("$w"); fi
    done
    table_print "Algorithm|Avg waiting|Avg turnaround|Avg response|Ctx switches" "${colored[@]}"
    msg_ok "Lowest average waiting time: $best ($best_wt)"
    section "Average waiting time chart"
    local maxw i
    maxw=$(printf '%s\n' "${wts[@]}" | sort -rn | head -n1 | awk '{printf "%d", $1+0.999}')
    for ((i = 0; i < ${#names[@]}; i++)); do
        printf '  %-5s %s %s\n' "${names[i]^^}" "$(ascii_bar "$(printf '%.0f' "${wts[i]}")" "${maxw:-1}" 40)" "${wts[i]}"
    done
    msg_info "CUPS itself = non-preemptive Priority + FCFS: a printer cannot pause half a page."
}

# ---- interactive ------------------------------------------------------------
input_manual() {
    local n i a b p spec=""
    ask n "How many jobs (1-15)" 4
    in_range "$n" 1 15 || { msg_err "Enter 1-15"; return 1; }
    for ((i = 1; i <= n; i++)); do
        while true; do
            ask a "P$i arrival time" "$((i - 1))"
            ask b "P$i burst (pages)" 3
            ask p "P$i priority 1-100" 50
            if is_int "$a" && is_pos_int "$b" && in_range "$p" 1 100; then break; fi
            msg_err "Arrival >= 0, burst > 0, priority 1-100. Try again."
        done
        spec+="$a,$b,$p;"
    done
    load_manual "$spec"
}

menu() {
    local c v
    load_sample
    while true; do
        clear_screen
        banner "MODULE 4 - CPU SCHEDULING SIMULATOR" "print jobs as processes: pages = burst time"
        show_workload
        cat <<EOF

  Data:  1) Sample set   2) Manual input   3) Real jobs from history   q) Set quantum (now $QUANTUM)
  Run:   4) FCFS   5) SJF   6) SRTF   7) Priority   8) Round Robin   9) Compare ALL
         0) Back
EOF
        ask c "Choose"
        case "$c" in
            1) load_sample; continue ;;
            2) input_manual || true; continue ;;
            3) ask v "How many recent jobs" 6
               if is_pos_int "$v" && [[ -s "$HISTORY_DB" ]]; then load_history "$v"; continue; fi
               msg_err "Need a number > 0 and some job history (print jobs first)" ;;
            q|Q) ask v "Quantum" "$QUANTUM"; if is_pos_int "$v"; then QUANTUM=$v; else msg_err "Quantum must be > 0"; fi; continue ;;
            4) report fcfs ;; 5) report sjf ;; 6) report srtf ;; 7) report prio ;; 8) report rr ;;
            9) compare_all ;;
            0) return 0 ;;
            *) msg_err "Invalid choice" ;;
        esac
        pause
    done
}

main() {
    (($# == 0)) && { menu; return; }
    local algo="all" src="sample" n=6
    while getopts ":a:s:q:n:h" opt; do
        case "$opt" in
            a) algo=$OPTARG ;;
            s) src=$OPTARG ;;
            q) is_pos_int "$OPTARG" || die "Quantum must be > 0"; QUANTUM=$OPTARG ;;
            n) is_pos_int "$OPTARG" || die "-n must be > 0"; n=$OPTARG ;;
            h) sed -n '2,23p' "$0" | sed 's/^# \{0,1\}//'; return 0 ;;
            :) die "Option -$OPTARG needs a value" ;;
            \?) die "Unknown option -$OPTARG (use -h)" ;;
        esac
    done
    case "$src" in
        sample) load_sample ;;
        history) load_history "$n" ;;
        *) load_manual "$src" ;;
    esac
    banner "MODULE 4 - CPU SCHEDULING SIMULATOR" "$SRC_DESC"
    show_workload
    if [[ "$algo" == all ]]; then
        for a in fcfs sjf srtf prio rr; do report "$a"; done
        compare_all
    else
        report "$algo"
    fi
}
if [[ "${PRINTOS_SCHEDULER_LIBRARY_ONLY:-0}" != 1 ]]; then
    main "$@"
fi
