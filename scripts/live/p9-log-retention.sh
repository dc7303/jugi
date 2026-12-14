#!/bin/sh
# Live checks for log retention. Once a day, jugi tick deletes the logs of the runs older than a job's logDays and keeps
# their run.json, keeps the logs of a blocked run while the job needs attention for it and those of a run whose
# fire time could still be caught up, and leaves a pass that stops halfway readable. jugi logs, with and without --raw
# and --stderr, and the app's explanation of a precheck's block say when retention deleted a log, also after the job's
# logDays changed, and jugi stats and jugi runs keep working from run.json. --log-days goes through jugi add, jugi edit,
# jugi show, and the app's job form, which the script draws with JugiMenu --render and reads with the Vision framework.
# Every run is written by hand with invented content and no tick starts a run, so no agent starts, and nothing appears
# on screen. Runs against fresh temporary homes, with a user home of its own in CFFIXED_USER_HOME, so it never changes
# ~/.jugi or ~/Library/LaunchAgents. Set JUGI and MENU to a jugi and a JugiMenu binary to check those instead of a
# release build of this checkout.
set -u

root=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d)
holder=""
trap '[ -z "$holder" ] || kill "$holder" 2>/dev/null; rm -rf "$work"' EXIT
trap 'exit 130' INT TERM HUP
export JUGI_HOME="$work/home" CFFIXED_USER_HOME="$work/user"
mkdir -p "$work/cwd" "$work/user" "$work/saved"
failures=0
now=$(date -u +%s)

check() {
    name=$1
    shift
    if "$@"; then
        echo "PASS $name"
    else
        echo "FAIL $name"
        failures=$((failures + 1))
    fi
}

quiet() {
    "$@" >>"$work/output.log" 2>&1
}

is_equal() {
    [ "$1" = "$2" ]
}

has() {
    grep -qF -- "$2" "$1"
}

# Prints nothing when the value is missing or null.
field() {
    plutil -extract "$2" raw -o - "$1" 2>/dev/null
}

# The lines of a text on one line, each followed by |.
one_line() {
    printf '%s\n' "$1" | tr '\n' '|'
}

# The names in a folder on one line, sorted.
names() {
    ls -A "$1" 2>/dev/null | sort | tr '\n' ' ' | sed 's/ $//'
}

du_bytes() {
    echo $(($(du -sk "$1" | cut -f1) * 1024))
}

# Usage: time_at <hours ago> <date format>
time_at() {
    date -u -r $((now - $1 * 3600)) +"$2"
}

succeeded='{"kind": "succeeded", "summary": "Wrote the digest."}'
login='{"kind": "blocked", "reason": "authentication", "on": "GitHub CLI", "detail": "gh asked for gh auth login"}'
offline='{"kind": "blocked", "reason": "precheck", "on": "./check.sh", "detail": "no network"}'
unstarted='{"kind": "failed", "exitCode": null, "message": "claude is not on the PATH"}'

# Usage: write_run <job> <hours ago> <outcome> [<log>...]
# Writes the run.json of a scheduled run that took 90 seconds, and each log named with invented content, and prints the
# run id.
write_run() {
    run_job=$1 run_start=$((now - $2 * 3600)) run_outcome=$3
    shift 3
    write_run_at "$run_job" "$run_start" "$run_start" $((run_start + 90)) "$run_outcome" "$@"
}

# Usage: write_run_at <job> <fire time> <start> <end> <outcome> [<log>...], with the times in seconds since 1970
# Writes the run.json of a scheduled run, and each log named with invented content, and prints the run id.
write_run_at() {
    run_job=$1 run_fire=$2 run_start=$3 run_end=$4 run_outcome=$5
    shift 5
    run_id=$(date -u -r "$run_fire" +%Y%m%dT%H%M%SZ)-s
    run_folder="$JUGI_HOME/runs/$run_job/$run_id"
    mkdir -p "$run_folder"
    printf '{"schemaVersion": 1, "id": "%s", "jobId": "%s", "trigger": "scheduled", "scheduledFor": "%s", "startedAt": "%s", "endedAt": "%s", "pid": 4242, "outcome": %s, "agent": "claude", "model": null, "effort": null, "sessionId": null, "costUSD": 0.05, "tokens": null}\n' \
        "$run_id" "$run_job" "$(date -u -r "$run_fire" +%Y-%m-%dT%H:%M:%SZ)" "$(date -u -r "$run_start" +%Y-%m-%dT%H:%M:%SZ)" \
        "$(date -u -r "$run_end" +%Y-%m-%dT%H:%M:%SZ)" "$run_outcome" >"$run_folder/run.json"
    for log in "$@"; do
        case $log in
        command.json) echo '{"schemaVersion": 1, "executable": "/opt/claude", "arguments": ["-p"], "cwd": "/tmp", "jobEnv": [], "shell": "/bin/zsh -l -i"}' ;;
        events.jsonl) printf '{"type":"assistant","message":{"content":[{"type":"text","text":"Read the notes of run %s."}]}}\n' "$run_id" ;;
        stderr.log) echo "warning: run $run_id found no notes from yesterday" ;;
        precheck.log) printf 'checking the network\nno network\n' ;;
        esac >"$run_folder/$log"
    done
    echo "$run_id"
}

# Adds a job that never comes due while the script runs, armed long before its runs so that they count.
add_job() {
    job_id=$1
    shift
    quiet "$jugi" add "$job_id" --cron "0 0 1 1 *" --cwd "$work/cwd" --prompt "Summarize the notes." "$@" ||
        check "jugi add $job_id $*" false
    sed -i '' "s/\"armedAt\": \"[^\"]*\"/\"armedAt\": \"$(time_at 400 %Y-%m-%dT%H:%M:%SZ)\"/" "$JUGI_HOME/jobs/$job_id/job.json"
}

# Runs a tick whose retention pass is due, as the first tick of a day is, and prints its exit code.
retention_pass() {
    rm -f "$JUGI_HOME/scheduler/retention"
    "$jugi" tick >"$work/tick.out" 2>"$work/tick.err"
    echo $?
}

tick_passed() {
    [ "$1" = 0 ] && has "$work/tick.out" "No run was due." && [ ! -s "$work/tick.err" ]
}

# Usage: logs <job> <run> [<option>] — runs jugi logs into logs.out and logs.err, and prints its exit code.
logs() {
    "$jugi" logs "$@" >"$work/logs.out" 2>"$work/logs.err"
    echo $?
}

if [ -n "${JUGI:-}" ] && [ -n "${MENU:-}" ]; then
    jugi=$JUGI
    menu=$MENU
elif quiet swift build --package-path "$root" -c release; then
    echo "PASS release build"
    bin=$(swift build --package-path "$root" -c release --show-bin-path)
    jugi="$bin/jugi"
    menu="$bin/JugiMenu"
else
    echo "FAIL release build"
    cat "$work/output.log"
    exit 1
fi

# A job that keeps logs for 2 days and runs for 4, with runs on both sides of each limit.
add_job logs-job --log-days 2 --history-days 4
expired=$(write_run logs-job 120 "$succeeded" command.json events.jsonl stderr.log)
old=$(write_run logs-job 72 "$succeeded" command.json events.jsonl stderr.log)
prechecked=$(write_run logs-job 60 "$offline" precheck.log)
never=$(write_run logs-job 55 "$unstarted")
recent=$(write_run logs-job 40 "$succeeded" command.json events.jsonl stderr.log)
cp -R "$JUGI_HOME/runs/logs-job" "$work/saved/"
"$jugi" stats logs-job --json >"$work/stats-before.json" 2>>"$work/output.log"
check "before the pass: jugi logs shows the events of the run 3 days old" \
    is_equal "$(logs logs-job "$old") $(sed -n 3p "$work/logs.out")" "0 Read the notes of run $old."

code=$(retention_pass)
check "the pass: jugi tick exits 0, starts nothing, and reports no problem" tick_passed "$code"
check "the pass deletes the run folder older than the job's 4 days of history" test ! -e "$JUGI_HOME/runs/logs-job/$expired"
check "the run 3 days old keeps run.json unchanged, an empty mark for each log, and an empty logs.deleted" sh -c '
    [ "$(ls -A "$1" | sort | tr "\n" " ")" = "command.json.deleted events.jsonl.deleted logs.deleted run.json stderr.log.deleted " ] &&
        cmp -s "$1/run.json" "$2/run.json" && [ ! -s "$1/command.json.deleted" ] && [ ! -s "$1/events.jsonl.deleted" ] &&
        [ ! -s "$1/stderr.log.deleted" ] && [ ! -s "$1/logs.deleted" ]' - "$JUGI_HOME/runs/logs-job/$old" "$work/saved/logs-job/$old"
check "the run that its precheck blocked 60 hours ago keeps run.json and the mark of precheck.log" \
    is_equal "$(names "$JUGI_HOME/runs/logs-job/$prechecked")" "logs.deleted precheck.log.deleted run.json"
check "the run whose agent never started had no log, so it gains only logs.deleted" \
    is_equal "$(names "$JUGI_HOME/runs/logs-job/$never")" "logs.deleted run.json"
check "the run 40 hours old keeps its logs unchanged" diff -r "$JUGI_HOME/runs/logs-job/$recent" "$work/saved/logs-job/$recent"

code=$(logs logs-job "$old")
check "jugi logs of the run 3 days old: its outcome from run.json, and that jugi deleted its logs and what remains" sh -c '
    [ "$1" = 0 ] && [ "$(sed -n 1p "$2")" = "Run $3 of logs-job, scheduled, started $4: succeeded: Wrote the digest." ] &&
        [ "$(sed -n 3,4p "$2")" = "jugi deleted the logs of this run when they passed the days that the job kept logs.
Its record remains: the line above, jugi runs logs-job, and jugi stats logs-job read it." ] && [ "$(wc -l <"$2")" -eq 4 ]' \
    - "$code" "$work/logs.out" "$old" "$(LC_ALL=C date -r $((now - 72 * 3600)) '+%a %Y-%m-%d %H:%M')"
for option in raw stderr; do
    file=events.jsonl
    [ "$option" = raw ] || file=stderr.log
    code=$(logs logs-job "$old" --$option)
    check "jugi logs --$option of the run 3 days old exits 1 and says that jugi deleted $file" is_equal "$code $(cat "$work/logs.err")" \
        "1 Error: Run $old has no $file any more: jugi deleted the logs of this run when they passed the days that the job kept logs. See its outcome with jugi logs logs-job $old."
done
code=$(logs logs-job "$prechecked")
check "jugi logs of the run that its precheck blocked says that jugi deleted what the precheck printed" \
    is_equal "$code $(one_line "$(sed -n 3,4p "$work/logs.out")")" \
    "0 The agent did not start in this run.|jugi deleted what the precheck printed when it passed the days that the job kept logs.|"
code=$(logs logs-job "$never" --raw)
check "jugi logs --raw of the run whose agent never started still says so, not that a log was deleted" \
    is_equal "$code $(cat "$work/logs.err")" "1 Error: Run $never has no events.jsonl, because its agent did not start."
code=$(logs logs-job "$recent")
check "jugi logs of the run 40 hours old shows its events" is_equal "$code $(sed -n 3p "$work/logs.out")" "0 Read the notes of run $recent."
"$jugi" runs logs-job >"$work/runs.out" 2>>"$work/output.log"
check "jugi runs lists the four runs that are kept, from their run.json" sh -c '
    [ "$(grep -c -- "-s " "$1")" = 4 ] && grep -q "^$2 .*succeeded: Wrote the digest" "$1"' - "$work/runs.out" "$old"
"$jugi" stats logs-job --json >"$work/stats.json" 2>>"$work/output.log"
check "jugi stats counts the runs whose agent started from the marks too: 2 timed and 2 without tokens, of 4" is_equal \
    "$(field "$work/stats.json" runs) $(field "$work/stats.json" seconds.runs) $(field "$work/stats.json" unreportedTokens)" "4 2 2"
check "jugi stats: the disk of the job is what du counts, and less than before the pass" sh -c '
    [ "$1" = "$2" ] && [ "$1" -lt "$3" ]' - "$(field "$work/stats.json" diskTotalBytes)" "$(du_bytes "$JUGI_HOME/runs/logs-job")" \
    "$(field "$work/stats-before.json" diskTotalBytes)"
echo "Disk of logs-job: $(field "$work/stats-before.json" diskTotalBytes) bytes in 5 run folders before the pass, $(field "$work/stats.json" diskTotalBytes) bytes in 4 after."
find "$JUGI_HOME/runs" -print | sort >"$work/after-first.txt"
code=$(retention_pass)
find "$JUGI_HOME/runs" -print | sort >"$work/after-second.txt"
check "a second pass exits 0 and changes nothing" sh -c '[ "$1" = 0 ] && [ ! -s "$2" ] && cmp -s "$3" "$4"' - "$code" \
    "$work/tick.err" "$work/after-first.txt" "$work/after-second.txt"
quiet "$jugi" edit logs-job --log-days 30
code=$(logs logs-job "$old")
check "after jugi edit --log-days 30, jugi logs of the run 3 days old names no number of days, which would now be 30" \
    is_equal "$code $(sed -n 3p "$work/logs.out")" "0 jugi deleted the logs of this run when they passed the days that the job kept logs."

# A job that needs attention for a login block 48 hours old keeps that run's logs until a pause, a resume, or a newer
# run clears the block. A job paused while the run was going, which then ended blocked, keeps them while paused.
add_job login-job --log-days 1
before=$(write_run login-job 60 "$succeeded" command.json events.jsonl stderr.log)
blocked=$(write_run login-job 48 "$login" command.json events.jsonl stderr.log)
code=$(retention_pass)
check "a job that needs attention: the pass deletes the logs of the run before the block and keeps the block's" sh -c '
    [ "$1" = 0 ] && [ "$(ls -A "$2" | sort | tr "\n" " ")" = "command.json.deleted events.jsonl.deleted logs.deleted run.json stderr.log.deleted " ] &&
        [ "$(ls -A "$3" | sort | tr "\n" " ")" = "command.json events.jsonl run.json stderr.log " ]' - "$code" \
    "$JUGI_HOME/runs/login-job/$before" "$JUGI_HOME/runs/login-job/$blocked"
quiet "$jugi" pause login-job
sed -i '' "s/\"armedAt\": \"[^\"]*\"/\"armedAt\": \"$(date -u -r $((now - 48 * 3600 + 30)) +%Y-%m-%dT%H:%M:%SZ)\"/" \
    "$JUGI_HOME/jobs/login-job/job.json"
code=$(retention_pass)
check "the same job paused while the blocked run was going: the pass keeps the block's logs" \
    is_equal "$code $(names "$JUGI_HOME/runs/login-job/$blocked")" "0 command.json events.jsonl run.json stderr.log"
quiet "$jugi" resume login-job
"$jugi" show login-job >"$work/show-login.out" 2>&1
code=$(retention_pass)
check "the same job resumed, so it no longer needs attention: the pass deletes the block's logs" sh -c '
    [ "$1" = 0 ] && ! grep -q "^Needs attention" "$2" && [ "$(ls -A "$3" | sort | tr "\n" " ")" = "command.json.deleted events.jsonl.deleted logs.deleted run.json stderr.log.deleted " ]' \
    - "$code" "$work/show-login.out" "$JUGI_HOME/runs/login-job/$blocked"
add_job cleared-job --log-days 1
cleared=$(write_run cleared-job 48 "$login" command.json events.jsonl stderr.log)
quiet "$jugi" pause cleared-job
code=$(retention_pass)
check "a job paused after its block, which the pause clears: the pass deletes the block's logs" \
    is_equal "$code $(names "$JUGI_HOME/runs/cleared-job/$cleared")" "0 command.json.deleted events.jsonl.deleted logs.deleted run.json stderr.log.deleted"

# The app explains a precheck's block from precheck.log, which the pass keeps while the job needs attention. The edge
# where a block counts again after its log went, as after the clock was set back, is written by hand.
add_job offline-job --log-days 1
offline_run=$(write_run offline-job 30 "$offline" precheck.log)
code=$(retention_pass)
"$menu" --dump-state >"$work/state.json" 2>>"$work/output.log"
row=0
while [ "$(field "$work/state.json" "rows.$row.id")" != offline-job ] && [ "$row" -lt 5 ]; do row=$((row + 1)); done
check "a precheck's block 30 hours old: the pass keeps precheck.log, and the app explains the block from it" is_equal \
    "$code $(names "$JUGI_HOME/runs/offline-job/$offline_run") | $(one_line "$(field "$work/state.json" "rows.$row.block.explanation")")" \
    "0 precheck.log run.json | checking the network|no network|"
rm "$JUGI_HOME/runs/offline-job/$offline_run/precheck.log"
: >"$JUGI_HOME/runs/offline-job/$offline_run/precheck.log.deleted"
"$menu" --dump-state >"$work/state.json" 2>>"$work/output.log"
check "a precheck's block whose log was deleted: the app keeps the recorded line and says that jugi deleted the rest" is_equal \
    "$(one_line "$(field "$work/state.json" "rows.$row.block.explanation")")" \
    "no network|jugi deleted the rest of what the precheck printed when it passed the days that the job kept logs.|"

# A pass that stops right after it deleted events.jsonl, as when the Mac shuts down: a small library, which the dynamic
# linker loads into jugi tick here, ends the tick once the deletion of that file returns.
cat >"$work/stop.c" <<'EOF'
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static int stopping_unlinkat(int folder, const char *name, int flags) {
    int result = unlinkat(folder, name, flags);
    if (strcmp(name, getenv("STOP_AFTER")) == 0) _exit(9);
    return result;
}

__attribute__((used, section("__DATA,__interpose"))) static const struct { const void *replacement, *replacee; }
    interposers[] = {{(const void *)stopping_unlinkat, (const void *)unlinkat}};
EOF
if quiet cc -dynamiclib "$work/stop.c" -o "$work/stop.dylib"; then
    export JUGI_HOME="$work/halfway"
    add_job halfway-job --log-days 1
    halfway=$(write_run halfway-job 30 "$succeeded" command.json events.jsonl stderr.log)
    DYLD_INSERT_LIBRARIES="$work/stop.dylib" STOP_AFTER=events.jsonl "$jugi" tick >/dev/null 2>>"$work/output.log"
    code=$?
    present() {
        for name in events.jsonl events.jsonl.deleted logs.deleted; do
            test -e "$JUGI_HOME/runs/halfway-job/$halfway/$name" && printf ' %s' "$name"
        done
    }
    check "a pass that stopped right after it deleted events.jsonl left the file's mark and no logs.deleted" is_equal \
        "$code:$(present)" "9: events.jsonl.deleted"
    code=$(logs halfway-job "$halfway")
    check "jugi logs of that run says that jugi deleted its logs" is_equal "$code $(sed -n 3p "$work/logs.out")" \
        "0 jugi deleted the logs of this run when they passed the days that the job kept logs."
    "$jugi" stats halfway-job --json >"$work/halfway.json" 2>>"$work/output.log"
    check "jugi stats of that run exits 0 and counts it as a run whose agent started" is_equal "$? $(field "$work/halfway.json" seconds.runs)" "0 1"
    code=$(retention_pass)
    check "the next pass exits 0 and finishes the deletion" is_equal "$code $(cat "$work/tick.err")$(names "$JUGI_HOME/runs/halfway-job/$halfway")" \
        "0 command.json.deleted events.jsonl.deleted logs.deleted run.json stderr.log.deleted"
    export JUGI_HOME="$work/home"
else
    check "cc builds the library that stops jugi tick halfway through the pass" false
fi

# A job that keeps logs for 1 day and catches up a fire time up to 2 days late. The first tick after the Mac wakes, 25
# hours after a fire time, starts the run of that fire time and then runs the day's pass. That run is written by hand,
# first as it is while it holds the job lock and writes its first run.json, then as it is once it ended. A pass runs
# only once the dry run finds the fire time claimed, so no tick starts the run.
export JUGI_HOME="$work/late"
fire=$(((now - 25 * 3600) / 60 * 60))
late="$JUGI_HOME/runs/late-job/$(date -u -r "$fire" +%Y%m%dT%H%M%SZ)-s"
quiet "$jugi" add late-job --cron "$(date -r "$fire" '+%M %H * * %w')" --cwd "$work/cwd" --prompt "Summarize the notes." \
    --catch-up-minutes 2880 --log-days 1 || check "jugi add late-job" false
sed -i '' "s/\"armedAt\": \"[^\"]*\"/\"armedAt\": \"$(time_at 400 %Y-%m-%dT%H:%M:%SZ)\"/" "$JUGI_HOME/jobs/late-job/job.json"
check "jugi tick --dry-run finds the fire time 25 hours ago due" sh -c '"$1" tick --dry-run | grep -q "^late-job  due: "' - "$jugi"
mkdir -p "$late"
printf '{"schemaVersion": 1, ' >"$late/.run.json.0F3C2A51-6E0B-4C4E-9F2D-7A1B3C5D9E80.tmp"
python3 -c '
import fcntl, sys, time
f = open(sys.argv[1], "a")
fcntl.lockf(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
print("locked", flush=True)
time.sleep(600)
' "$JUGI_HOME/runs/late-job/.lock" >"$work/lock.out" 2>&1 &
holder=$!
i=0
while ! grep -q locked "$work/lock.out" && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
if "$jugi" tick --dry-run | grep -q "^late-job  not due: the run for .* has started already"; then
    code=$(retention_pass)
    check "the pass of that tick leaves the run's claim as the run left it, with its first run.json being written" is_equal \
        "$code $(cat "$work/tick.err")| $(names "$late")" "0 | .run.json.0F3C2A51-6E0B-4C4E-9F2D-7A1B3C5D9E80.tmp"
    kill "$holder"
    holder=""
    rm -r "$late"
    quiet write_run_at late-job "$fire" $((now - 300)) $((now - 60)) "$succeeded" command.json events.jsonl stderr.log
    code=$(retention_pass)
    check "once that run ended, the next pass keeps its logs, because its fire time could still be caught up" is_equal \
        "$code $(cat "$work/tick.err")| $(names "$late")" "0 | command.json events.jsonl run.json stderr.log"
else
    check "jugi tick --dry-run finds the fire time 25 hours ago claimed, so a tick starts no run" false
fi

# --log-days through jugi add, jugi edit, jugi show, and the app's form.
export JUGI_HOME="$work/options"
show_logs() {
    "$jugi" show opt-job 2>&1 | sed -n 's/^Logs  *//p'
}
code=0
"$jugi" add opt-job --hourly --cwd "$work/cwd" --prompt "Report." --log-days 3 >/dev/null 2>>"$work/output.log" || code=$?
check "jugi add --log-days 3 writes logDays 3, and jugi show shows it under History" is_equal \
    "$code $(field "$JUGI_HOME/jobs/opt-job/job.json" logDays) $(show_logs) $("$jugi" show opt-job | grep -A 1 '^History' | sed -n '2s/  .*//p')" \
    "0 3 3 days Logs"
code=0
"$jugi" edit opt-job --log-days 9 >/dev/null 2>>"$work/output.log" || code=$?
check "jugi edit --log-days 9 changes it" is_equal "$code $(field "$JUGI_HOME/jobs/opt-job/job.json" logDays) $(show_logs)" "0 9 9 days"
for command in "add bad-job --hourly --cwd $work/cwd --prompt Report." "edit opt-job"; do
    # shellcheck disable=SC2086
    "$jugi" $command --log-days 0 >/dev/null 2>"$work/refused.err"
    check "jugi ${command%% *} --log-days 0 exits 1 and says why" is_equal "$? $(cat "$work/refused.err")" \
        "1 Error: logDays must be at least 1, but it is 0."
done
check "the refused add and edit changed nothing" is_equal "$(names "$JUGI_HOME/jobs") $(field "$JUGI_HOME/jobs/opt-job/job.json" logDays)" "opt-job 9"
sed -i '' '/"logDays"/d' "$JUGI_HOME/jobs/opt-job/job.json"
check "a job.json without logDays, as an older jugi wrote, keeps logs for 7 days" is_equal "$(show_logs)" "7 days"
quiet "$jugi" edit opt-job --name "Options job"
check "the next jugi edit writes logDays 7" is_equal "$(field "$JUGI_HOME/jobs/opt-job/job.json" logDays)" 7
check "jugi add --help names --log-days" sh -c '"$1" add --help | grep -q -- "--log-days <days>"' - "$jugi"
quiet "$jugi" edit opt-job --log-days 3 --history-days 30
cat >"$work/ocr.swift" <<'EOF'
import Foundation
import Vision

// Prints each line of text in the picture with the middle of its box, from the bottom left, in parts of the picture.
let request = VNRecognizeTextRequest()
request.recognitionLevel = .accurate
request.usesLanguageCorrection = false
try VNImageRequestHandler(url: URL(fileURLWithPath: CommandLine.arguments[1])).perform([request])
for observation in request.results ?? [] {
    guard let text = observation.topCandidates(1).first?.string else { continue }
    print(String(format: "%.3f\t%.3f\t%@", observation.boundingBox.midX, observation.boundingBox.midY, text))
}
EOF
if quiet "$menu" --render "$work/render" && quiet swiftc -O "$work/ocr.swift" -o "$work/ocr" && "$work/ocr" "$work/render/form-edit.png" >"$work/form.txt"; then
    # The value of a field is the text to the right of its label on the same line.
    check "the app's edit form shows Keep logs (days) 3 in Advanced, under Keep history (days) 30" python3 - "$work/form.txt" <<'EOF'
import sys
lines = [line.rstrip("\n").split("\t") for line in open(sys.argv[1], encoding="utf-8")]
boxes = [(float(x), float(y), text.strip()) for x, y, text in lines]
def value(label):
    found = [(x, y) for x, y, text in boxes if text == label]
    if len(found) != 1:
        return -1, None
    x, y = found[0]
    right = sorted((bx, text) for bx, by, text in boxes if abs(by - y) < 0.01 and bx > x)
    return y, right[0][1] if right else None
# Vision reads the arrow before the heading as a letter.
headings = [y for x, y, text in boxes if text.endswith(" Advanced")]
advanced_y = headings[0] if len(headings) == 1 else -1
history_y, history = value("Keep history (days)")
logs_y, logs = value("Keep logs (days)")
print(f"Keep history (days) {history}, Keep logs (days) {logs}", file=sys.stderr)
sys.exit(0 if history == "30" and logs == "3" and advanced_y > history_y > logs_y >= 0 else 1)
EOF
else
    check "JugiMenu --render draws the edit form, and the Vision reader builds and reads it" false
fi

[ "$failures" = 0 ] || {
    echo "Output of the commands that the checks ran:"
    cat "$work/output.log"
    exit 1
}
