#!/bin/sh
# Live checks for P5 against the real launchd of this Mac and the real Claude Code, with model haiku and effort low.
# Each home is a temporary folder, so the default entry and ~/.jugi are never touched. Checks 1 and 14 call the model,
# once each.
set -u

root=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d) || exit 1
private_root=$(mktemp -d /private/tmp/jugi-p5.XXXXXX) || exit 1
private_home="$private_root/home"
mixed_home="$work/mixed"
export JUGI_HOME="$work/home"
uid=$(id -u)
agents="$HOME/Library/LaunchAgents"
default_label=io.github.dc7303.jugi.tick
labels=""
failures=0
cost=0
script_pid=$$
busy_pids=""
: >"$work/started"

# Starts one CPU-bound loop for each core. Each loop ends with this script, however the script ends, and after 240 s.
start_busy_loops() {
    i=0
    while [ "$i" -lt "$(sysctl -n hw.ncpu)" ]; do
        /usr/bin/yes >/dev/null &
        busy_pids="$busy_pids $!"
        watch_busy_loop "$!" &
        i=$((i + 1))
    done
}

# Stops watching when the loop is gone, so it never signals a process that later gets the loop's process id.
watch_busy_loop() {
    t=0
    while kill -0 "$1" 2>/dev/null && kill -0 "$script_pid" 2>/dev/null && [ "$t" -lt 240 ]; do
        sleep 1
        t=$((t + 1))
    done
    kill "$1" 2>/dev/null
}

stop_busy_loops() {
    [ -n "$busy_pids" ] && kill $busy_pids 2>/dev/null
    busy_pids=""
}

stop_runs() {
    pkill -f "$work/[a-z]*/jugi run" 2>/dev/null
    i=0
    while pgrep -f "$work/[a-z]*/jugi run" >/dev/null && [ "$i" -lt 50 ]; do
        sleep 0.2
        i=$((i + 1))
    done
    pkill -9 -f "$work/[a-z]*/jugi run" 2>/dev/null
}

cleanup() {
    stop_busy_loops
    if [ -x "$work/bin/jugi" ]; then
        "$work/bin/jugi" scheduler off >/dev/null 2>&1
        JUGI_HOME="$private_home" "$work/bin/jugi" scheduler off >/dev/null 2>&1
        JUGI_HOME="$mixed_home" "$work/bin/jugi" scheduler off >/dev/null 2>&1
    fi
    for label in $labels; do
        launchctl bootout "gui/$uid/$label" >/dev/null 2>&1
        rm -f "$agents/$label.plist"
    done
    stop_runs
    rm -rf "$work" "$private_root"
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP

pass() {
    echo "PASS $1"
}

fail() {
    echo "FAIL $1"
    failures=$((failures + 1))
}

quiet() {
    "$@" >>"$work/output.log" 2>&1
}

# Reads a value from a JSON file. Prints nothing when the value is missing or null.
field() {
    plutil -extract "$2" raw -o - "$1" 2>/dev/null
}

load() {
    sysctl -n vm.loadavg | tr -d '{}' | xargs
}

default_state() {
    if launchctl print "gui/$uid/$default_label" >/dev/null 2>&1; then echo "default entry loaded"; else echo "default entry not loaded"; fi
    stat -f 'default entry file %m %z' "$agents/$default_label.plist" 2>/dev/null || echo "no default entry file"
    if [ -e "$HOME/.jugi" ]; then echo "~/.jugi exists"; else echo "no ~/.jugi"; fi
}

run_folder() {
    echo "$JUGI_HOME/runs/$1/$(date -u -r "$2" +%Y%m%dT%H%M%SZ)-s"
}

iso() {
    date -u -r "$1" +%Y-%m-%dT%H:%M:%SZ
}

size() {
    stat -f %z "$1" 2>/dev/null || echo 0
}

wait_for_heartbeat() {
    while :; do
        beat=$(head -n 1 "$JUGI_HOME/scheduler/heartbeat" 2>/dev/null)
        beat_at=$(date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$beat" +%s 2>/dev/null || echo 0)
        [ "$beat_at" -ge "$1" ] && return 0
        [ "$(date +%s)" -gt $(($1 + $2)) ] && return 1
        sleep 1
    done
}

wait_for_last_exit_code() {
    i=0
    while :; do
        "$jugi" scheduler status --json >"$work/status.json" 2>>"$work/output.log"
        last_exit_code=$(field "$work/status.json" launchd.lastExitCode)
        [ "$last_exit_code" = "$1" ] && return 0
        [ "$i" -ge "$2" ] && return 1
        sleep 1
        i=$((i + 1))
    done
}

wait_for_outcome() {
    while [ -z "$(field "$1/run.json" outcome.kind)" ]; do
        [ "$(date +%s)" -gt "$2" ] && return 1
        sleep 1
    done
}

ended_after() {
    ended=$(date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$(field "$1/run.json" endedAt)" +%s 2>/dev/null || echo "$2")
    echo $((ended - $2))
}

epoch() {
    date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$1" +%s 2>/dev/null || echo 0
}

# The priority and the seconds of the work that check 12's precheck printed, such as "31 2.41".
work_line() {
    sed -n 's/^pri=\([0-9]*\) took=\([0-9.]*\)$/\1 \2/p' "$1/precheck.log" 2>/dev/null
}

echo "Machine: $(sysctl -n hw.ncpu) cores, load averages $(load) at the start."
if quiet swift build --package-path "$root" -c release --product jugi; then
    pass "release build"
else
    fail "release build"
    cat "$work/output.log"
    exit 1
fi
mkdir -p "$work/bin" "$work/gone" "$work/minute" "$work/attention" "$work/overlap" "$work/pair" "$work/good"
cp "$(swift build --package-path "$root" -c release --show-bin-path)/jugi" "$work/bin/jugi"
jugi="$work/bin/jugi"

"$jugi" scheduler status --json >"$work/status.json" 2>>"$work/output.log"
label=$(field "$work/status.json" label)
JUGI_HOME="$private_home" "$jugi" scheduler status --json >"$work/private.json" 2>>"$work/output.log"
private_label=$(field "$work/private.json" label)
JUGI_HOME="$mixed_home" "$jugi" scheduler status --json >"$work/mixed.json" 2>>"$work/output.log"
mixed_label=$(field "$work/mixed.json" label)
labels="$label $private_label $mixed_label"
if [ -z "$label" ] || [ -z "$private_label" ] || [ -z "$mixed_label" ] || [ "$label" = "$default_label" ] ||
    [ "$private_label" = "$default_label" ] || [ "$mixed_label" = "$default_label" ]; then
    fail "each temporary home has a label of its own (got '$label', '$private_label', and '$mixed_label')"
    exit 1
fi
before=$(default_state)

if ! quiet "$jugi" scheduler on --program "$jugi"; then
    fail "jugi scheduler on loads the entry, and launchd runs a tick"
    sed "s|$HOME|~|g" "$work/output.log"
    exit 1
fi

# The jobs must be set up before T, the next minute: the job for T must exist before T, and the attention job must
# need attention before the tick at T runs. With less than setup_seconds left, T moves one minute on.
setup_seconds=25
now=$(date +%s)
[ $((60 - now % 60)) -lt "$setup_seconds" ] && sleep $((60 - now % 60 + 1))
now=$(date +%s)
fire=$(((now / 60 + 1) * 60))
next=$((fire + 60))
quiet "$jugi" add minute --cron "$(date -r "$fire" +'%M %H') * * *" --model haiku --effort low --timeout-minutes 5 \
    --cwd "$work/minute" --precheck 'ps -o pri= -p $$' --prompt "Reply with the single word ready."
quiet "$jugi" add attention --cron '* * * * *' --cwd "$work/attention" --precheck 'echo "The token expired."; exit 1' \
    --prompt "Reply with the single word ready."
quiet "$jugi" run attention
"$jugi" show attention --json >"$work/attention-before.json" 2>>"$work/output.log"
quiet "$jugi" add overlap --cron '* * * * *' --cwd "$work/overlap" --precheck 'sleep 75; exit 1' \
    --prompt "Reply with the single word ready."
# Check 12: the same CPU-bound work in a run that launchd starts at next and in a run that this script starts in the same
# second. Each precheck prints its priority and how long the work took, then fails, so no agent starts.
cat >"$work/pair/work.zsh" <<'EOF'
zmodload zsh/datetime
start=$EPOCHREALTIME
i=0
while (( i < 2000000 )); do (( i++ )); done
printf 'pri=%s took=%.2f\n' "$(ps -o pri= -p $$ | tr -d ' ')" $(( EPOCHREALTIME - start ))
EOF
quiet "$jugi" add paired-launchd --cron "$(date -r "$next" +'%M %H') * * *" --cwd "$work/pair" \
    --precheck "/bin/zsh -f $work/pair/work.zsh; exit 1" --prompt "Reply with the single word ready."
quiet "$jugi" add paired-manual --cron "$(date -r $((fire - 120)) +'%M %H') * * *" --cwd "$work/pair" \
    --precheck "/bin/zsh -f $work/pair/work.zsh; exit 1" --prompt "Reply with the single word ready."
# Check 14: a home with a good job for T and a job.json that is not JSON.
quiet env JUGI_HOME="$mixed_home" "$jugi" add good --cron "$(date -r "$fire" +'%M %H') * * *" --model haiku --effort low \
    --timeout-minutes 5 --cwd "$work/good" --prompt "Reply with the single word ready."
mkdir -p "$mixed_home/jobs/broken" && echo 'not json' >"$mixed_home/jobs/broken/job.json"
quiet env JUGI_HOME="$mixed_home" "$jugi" scheduler on --program "$jugi"
head -c 600000 /dev/zero | tr '\0' x >"$JUGI_HOME/scheduler/tick.log"
tick_log_file=$(stat -f %i "$JUGI_HOME/scheduler/tick.log")
echo "Waiting for the tick at $(date -r "$fire" +%H:%M:%S) and the one after it."

folder=$(run_folder minute "$fire")
if wait_for_outcome "$folder" $((fire + 90)) && [ "$(field "$folder/run.json" outcome.kind)" = succeeded ] &&
    [ "$(field "$folder/run.json" trigger)" = scheduled ] && [ "$(field "$folder/run.json" scheduledFor)" = "$(iso "$fire")" ]; then
    pass "1 the job scheduled for the next minute got a scheduled run record that succeeded $(ended_after "$folder" "$fire") s after its fire time (load $(load))"
else
    fail "1 the job scheduled for the next minute got a scheduled run record that succeeded within 90 s (outcome '$(field "$folder/run.json" outcome.kind) $(field "$folder/run.json" outcome.on)', heartbeat $(cat "$JUGI_HOME/scheduler/heartbeat" 2>/dev/null))"
    echo "If the Mac slept, launchd ran the tick late. The last power events:"
    pmset -g log | grep -E ' (Sleep|Wake|DarkWake) ' | tail -3
fi
spent=$(field "$folder/run.json" costUSD) && cost=$(echo "$cost + $spent" | bc -l)

priority=$(tr -d ' \n' <"$folder/precheck.log" 2>/dev/null)
here=$(sh -c 'ps -o pri= -p $$' | tr -d ' ')
if [ -n "$priority" ] && [ "$priority" -ge "$here" ] 2>/dev/null; then
    pass "8 the precheck of the launchd-started run ran at priority $priority, and a process that this script starts runs at $here"
else
    fail "8 the precheck of the launchd-started run ran at the priority of a process that this script starts, $here (precheck.log: '${priority}')"
fi

# Check 12 keeps every core busy from 10 s before the tick at next until both of its runs have ended, as a build would.
[ "$(date +%s)" -lt $((next - 10)) ] && sleep $((next - 10 - $(date +%s)))
start_busy_loops
pair_scheduled=$(run_folder paired-launchd "$next")
while [ ! -d "$pair_scheduled" ] && [ "$(date +%s)" -le $((next + 30)) ]; do sleep 0.1; done
[ -d "$pair_scheduled" ] && "$jugi" run paired-manual >>"$work/output.log" 2>&1 &

if wait_for_heartbeat "$next" 90; then
    folder=$(run_folder overlap "$next")
    if wait_for_outcome "$folder" $((next + 60)) && [ "$(field "$folder/run.json" outcome.kind)" = skipped ] &&
        [ "$(field "$folder/run.json" outcome.reason)" = overlap ]; then
        pass "3 the run for $(date -r "$next" +%H:%M) found the run for $(date -r "$fire" +%H:%M) still going and was recorded as skipped with reason overlap"
    else
        fail "3 the run for the next fire time is skipped while the earlier one goes (outcome '$(field "$folder/run.json" outcome.kind) $(field "$folder/run.json" outcome.reason)')"
    fi

    # Check 2 counts after the run for overlap has ended. The tick starts runs in job id order, and a run claims its
    # folder first, so a run started for attention would have its folder by then.
    attention_runs=$(find "$JUGI_HOME/runs/attention" -name '*-s' 2>/dev/null | wc -l | tr -d ' ')
    "$jugi" show attention --json >"$work/attention.json" 2>>"$work/output.log"
    attention_before=$(field "$work/attention-before.json" status.kind)
    if [ "$attention_runs" = 0 ] && [ "$attention_before" = needsAttention ] &&
        [ "$(field "$work/attention.json" status.kind)" = needsAttention ]; then
        pass "2 the job that needs attention was not started at $(date -r "$fire" +%H:%M) or $(date -r "$next" +%H:%M)"
    else
        fail "2 the job that needs attention was not started ($attention_runs scheduled runs, status $attention_before before the ticks and $(field "$work/attention.json" status.kind) after)"
    fi

    old_size=$(size "$JUGI_HOME/scheduler/tick.log.old")
    new_size=$(size "$JUGI_HOME/scheduler/tick.log")
    if [ "$old_size" -ge 600000 ] && [ "$new_size" -lt 524288 ] &&
        [ "$(stat -f %i "$JUGI_HOME/scheduler/tick.log" 2>/dev/null)" = "$tick_log_file" ]; then
        pass "9 the tick copied the 600,000-byte tick.log to tick.log.old and emptied tick.log, which stayed the same file ($new_size bytes now)"
    else
        fail "9 the tick copies a tick.log over 512 KiB to tick.log.old and empties the same file (tick.log.old $old_size bytes, tick.log $new_size bytes, inode $(stat -f %i "$JUGI_HOME/scheduler/tick.log" 2>/dev/null) for $tick_log_file)"
    fi
else
    fail "2, 3, and 9: no tick ran within 90 s of $(date -r "$next" +%H:%M:%S) (heartbeat $(cat "$JUGI_HOME/scheduler/heartbeat" 2>/dev/null))"
    pmset -g log | grep -E ' (Sleep|Wake|DarkWake) ' | tail -3
fi

pair_manual=$(find "$JUGI_HOME/runs/paired-manual" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | head -1)
wait_for_outcome "$pair_scheduled" $((next + 150))
[ -n "$pair_manual" ] && wait_for_outcome "$pair_manual" $((next + 150))
busy_load=$(load)
stop_busy_loops
read -r scheduled_priority scheduled_took <<EOF
$(work_line "$pair_scheduled")
EOF
read -r manual_priority manual_took <<EOF
$(work_line "$pair_manual")
EOF
apart=$(($(epoch "$(field "$pair_manual/run.json" startedAt)") - $(epoch "$(field "$pair_scheduled/run.json" startedAt)")))
if [ -n "$scheduled_took" ] && [ -n "$manual_took" ] && [ "${apart#-}" -le 2 ] &&
    awk -v s="$scheduled_took" -v m="$manual_took" 'BEGIN { exit !(s <= 2 * m) }'; then
    pass "12 with $(sysctl -n hw.ncpu) busy loops, the precheck of the launchd-started run did its work in $scheduled_took s at priority $scheduled_priority, and the one started by hand ${apart#-} s apart in $manual_took s at priority $manual_priority (load $busy_load)"
else
    fail "12 with every core busy, the launchd-started run takes at most twice as long as one started by hand in the same second (launchd: '$scheduled_took' s at priority '$scheduled_priority', outcome $(field "$pair_scheduled/run.json" outcome.kind) $(field "$pair_scheduled/run.json" outcome.reason) $(field "$pair_scheduled/run.json" outcome.message); by hand: '$manual_took' s at priority '$manual_priority'; started $apart s apart; load $busy_load)"
fi

good=$mixed_home/runs/good/$(date -u -r "$fire" +%Y%m%dT%H%M%SZ)-s
wait_for_outcome "$good" $((fire + 90))
spent=$(field "$good/run.json" costUSD) && cost=$(echo "$cost + $spent" | bc -l)
JUGI_HOME="$mixed_home" "$jugi" scheduler status >"$work/mixed-status.out" 2>&1
mixed_status=$?
JUGI_HOME="$mixed_home" "$jugi" scheduler status --json >"$work/mixed.json" 2>>"$work/output.log"
JUGI_HOME="$mixed_home" "$jugi" doctor >"$work/mixed-doctor.out" 2>&1
mixed_doctor=$?
failed_lines=$(grep -c '^FAIL' "$work/mixed-doctor.out")
if [ "$(field "$good/run.json" outcome.kind)" = succeeded ] && [ "$mixed_status" = 0 ] &&
    [ "$(field "$work/mixed.json" launchd.lastExitCode)" = 0 ] && ! grep -q 'not working' "$work/mixed-status.out" &&
    grep -qx '1 job cannot run: broken. jugi doctor shows why.' "$work/mixed-status.out" &&
    [ "$mixed_doctor" = 1 ] && [ "$failed_lines" = 1 ] && grep -q '^FAIL  job broken' "$work/mixed-doctor.out"; then
    pass "14 with a job.json that is not JSON next to a good job, the good job's scheduled run succeeded, the ticks exited with 0, scheduler status said on and named the broken job in one line, and doctor failed only that job"
else
    fail "14 one broken job among good ones: the good job runs, status does not say not working, and doctor fails only the broken job (good run '$(field "$good/run.json" outcome.kind)', status exit $mixed_status, last exit code '$(field "$work/mixed.json" launchd.lastExitCode)', doctor exit $mixed_doctor with $failed_lines FAIL lines)"
    sed "s|$HOME|~|g" "$work/mixed-status.out" "$work/mixed-doctor.out"
fi
quiet env JUGI_HOME="$mixed_home" "$jugi" scheduler off

cp "$jugi" "$work/gone/jugi"
if quiet "$jugi" scheduler on --program "$work/gone/jugi"; then
    rm "$work/gone/jugi"
    removed=$(date +%s)
    quiet launchctl kickstart "gui/$uid/$label"
    wait_for_last_exit_code 78 30
    "$jugi" doctor >"$work/doctor.out" 2>&1
    code=$?
    took=$(($(date +%s) - removed))
    if [ "$code" = 1 ] && grep '^FAIL  scheduler' "$work/doctor.out" | grep -F "$work/gone/jugi" | grep -q 'exit code 78'; then
        pass "4 with the entry's program deleted, jugi doctor exited with 1, named the program, and said that launchd could not start the tick (exit code 78), $took s after the deletion"
    else
        fail "4 with the entry's program deleted, jugi doctor exits with 1, names the program, and gives launchd's exit code 78 (exit $code, last exit code '$last_exit_code')"
        sed "s|$HOME|~|g" "$work/doctor.out"
    fi
else
    fail "4 jugi scheduler on --program loads an entry for a second copy of jugi"
fi

quiet "$jugi" scheduler on --program "$jugi"
first=$?
quiet "$jugi" scheduler on --program "$jugi"
second=$?
count=$(launchctl list | grep -cF "$label")
"$jugi" scheduler status --json >"$work/status.json" 2>>"$work/output.log"
status=$?
if [ "$first" = 0 ] && [ "$second" = 0 ] && [ "$count" = 1 ] && [ "$status" = 0 ] && [ "$(field "$work/status.json" program)" = "$jugi" ]; then
    pass "6 jugi scheduler on twice left exactly one loaded entry, which runs the new program and passes jugi scheduler status"
else
    fail "6 jugi scheduler on twice leaves exactly one loaded entry (exits $first and $second, $count entries, status exit $status)"
fi

# /usr/bin/true never writes the heartbeat, while the entry loaded just before wrote one at its load.
"$jugi" scheduler on --program /usr/bin/true >"$work/true.out" 2>&1
code=$?
if [ "$code" = 1 ] && grep -q 'but within 10 seconds no tick wrote the id of this entry into the heartbeat' "$work/true.out"; then
    pass "13 jugi scheduler on right after another on, with a program that writes no heartbeat, said that no tick wrote the id of its entry and exited with 1"
else
    fail "13 jugi scheduler on reports a tick only when the entry it loaded wrote the heartbeat (exit $code: $(head -c 300 "$work/true.out"))"
fi

quiet "$jugi" scheduler off
first=$?
quiet "$jugi" scheduler off
second=$?
if [ "$first" = 0 ] && [ "$second" = 0 ] && ! launchctl list | grep -qF "$label" && [ ! -e "$agents/$label.plist" ]; then
    pass "5 after jugi scheduler off, launchctl list has no entry for this home and its file is gone; off again also exits with 0"
else
    fail "5 after jugi scheduler off, no entry is loaded and the file is gone (exits $first and $second)"
fi

if [ -e "$private_home" ]; then private_existed=yes; else private_existed=no; fi
JUGI_HOME="$private_home" "$jugi" scheduler on --program "$jugi" >>"$work/output.log" 2>&1
on=$?
modes=$(stat -f %Lp "$private_home" "$private_home/scheduler" 2>/dev/null | paste -sd ' ' -)
JUGI_HOME="$private_home" "$jugi" scheduler status --json >"$work/private.json" 2>>"$work/output.log"
status=$?
JUGI_HOME="$private_home" "$jugi" scheduler off >>"$work/output.log" 2>&1
off=$?
if [ "$private_existed" = no ] && [ "$on" = 0 ] && [ "$modes" = "700 700" ] && [ "$status" = 0 ] &&
    [ "$(field "$work/private.json" label)" = "$private_label" ] && [ "$off" = 0 ] &&
    ! launchctl list | grep -qF "$private_label" && [ ! -e "$agents/$private_label.plist" ]; then
    pass "7 for a home under /private that did not exist, jugi scheduler on created it and its scheduler folder with mode 700, status found the entry, and off left no entry or file"
else
    fail "7 for a home under /private, on, status, and off agree on one entry, and the folders are private (home existed before: $private_existed, exits $on, $status, $off, modes '$modes')"
fi

echo "The runs cost \$$(printf '%.4f' "$cost") in total."
if [ "$failures" -gt 0 ]; then
    echo "Output of the jugi commands:"
    sed "s|$HOME|~|g" "$work/output.log"
fi
jugi_changed=$(find "$HOME/.jugi" -newer "$work/started" 2>/dev/null | head -1)

cleanup
trap - EXIT
after=$(default_state)
if [ "$before" = "$after" ] && [ -z "$jugi_changed" ]; then
    pass "10 the default entry and ~/.jugi are as they were: $(echo "$after" | paste -sd ';' -)"
else
    fail "10 the default entry and ~/.jugi are as they were (before: $(echo "$before" | paste -sd ';' -); after: $(echo "$after" | paste -sd ';' -))"
fi
left=$(launchctl list | grep -F -e "$label" -e "$private_label" -e "$mixed_label")
files=$(ls "$agents" | grep -F -e "$label" -e "$private_label" -e "$mixed_label")
if [ -z "$left" ] && [ -z "$files" ] && [ ! -e "$work" ] && [ ! -e "$private_root" ] && ! pgrep -f "$work/[a-z]*/jugi run" >/dev/null; then
    pass "11 no entry, entry file, run, or temporary folder of this script is left (load $(load))"
else
    fail "11 nothing of this script is left (entries '$left', files '$files')"
fi

if [ "$failures" -gt 0 ]; then
    echo "$failures check(s) failed."
    exit 1
fi
echo "All checks passed."
