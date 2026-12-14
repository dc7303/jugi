#!/bin/bash
# Measures the release menu bar app's memory footprint and its CPU time over 5 minutes with the panel closed, and fails
# a case above 50 MB or 0.5% mean CPU, or above 0.35% for growing2. The CPU time is the app's own and that of the
# processes it started and ended, such as the launchctl that tells it how the last tick ended. Each case has 10 jobs
# and a scheduler that jugi scheduler on loaded into launchd, with a fake tick as its program that writes the heartbeat
# every minute and starts no job:
#   plain    the jobs have no runs.
#   history  30 days of runs: two jobs that run every minute hold 43,200 run records each, and eight hourly jobs hold
#            720 each.
#   growing  the history case while one of the two minutely jobs gets a new run every minute, written as a run writes
#            it: the run folder, then run.json with the start while it holds the job lock, then run.json with the
#            outcome 20 seconds later.
#   growing2 the history case while both minutely jobs get a new run every minute, written in the same way.
# Give the names of the cases to run; with none, it runs all four. The app runs on temporary jugi homes, with
# CFFIXED_USER_HOME set to a temporary user home, so it never reads ~/.jugi or the real ~/Library/LaunchAgents, and the
# script turns each scheduler off when it ends. bash, because zsh renices its background jobs.
set -u

root=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d)
cases=${*:-plain history growing growing2}
app=""
writers=""
schedulers=""

cleanup() {
    for pid in $writers $app; do kill "$pid" 2>/dev/null; done
    wait
    for homes in $schedulers; do
        JUGI_HOME="${homes%%:*}" CFFIXED_USER_HOME="${homes#*:}" "$jugi" scheduler off >/dev/null 2>&1 ||
            echo "FAIL jugi scheduler off for ${homes%%:*}"
    done
    rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

for name in $cases; do
    case $name in
    plain | history | growing | growing2) ;;
    *) echo "unknown case '$name': give plain, history, growing, or growing2"; exit 64 ;;
    esac
done

swift build --package-path "$root" -c release >"$work/build.log" 2>&1 || { cat "$work/build.log"; echo "FAIL release build"; exit 1; }
# Copies, so that a build during the measurement cannot change the binaries that a later case starts.
mkdir -p "$work/bin" "$work/cwd"
cp "$(swift build --package-path "$root" -c release --show-bin-path)"/{jugi,JugiMenu} "$work/bin/"
jugi="$work/bin/jugi"
menu="$work/bin/JugiMenu"

# Stands in for jugi tick in the entry that jugi scheduler on writes: it writes the heartbeat with the entry's id, as
# jugi tick does, and starts no run.
cat >"$work/bin/tick" <<'EOF'
#!/bin/sh
[ "$1" = tick ] || exit 64
printf '%s\n%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$JUGI_ENTRY_ID" >"$JUGI_HOME/scheduler/heartbeat.new" &&
    mv "$JUGI_HOME/scheduler/heartbeat.new" "$JUGI_HOME/scheduler/heartbeat"
EOF
chmod +x "$work/bin/tick"

# Turns on the scheduler of home $1 with user home $2 as a person does, with the fake tick as its program.
healthy() {
    schedulers="$schedulers $1:$2"
    JUGI_HOME="$1" CFFIXED_USER_HOME="$2" "$jugi" scheduler on --program "$work/bin/tick" >>"$work/setup.log" 2>&1 ||
        { cat "$work/setup.log"; echo "FAIL jugi scheduler on for $1"; exit 1; }
    echo "Loaded $(JUGI_HOME="$1" CFFIXED_USER_HOME="$2" "$jugi" scheduler status --json | plutil -extract label raw -o - -) for $1."
}

add() {
    JUGI_HOME="$1" "$jugi" add "$2" --name "$3" "${@:4}" --cwd "$work/cwd" --prompt "Benchmark job." >>"$work/setup.log" 2>&1 ||
        { cat "$work/setup.log"; echo "FAIL jugi add $2"; exit 1; }
}

# Writes $3 finished runs of job $2 into home $1, $4 seconds apart, the newest $4 seconds before the time $5, and moves
# the job's armedAt back before them, so that its newest run counts as for a job that has run for a month.
write_runs() {
    perl -MPOSIX=strftime -e '
        my ($runs, $job, $count, $step, $end) = @ARGV;
        mkdir $runs, 0700;
        for my $i (1 .. $count) {
            my $start = $end - $i * $step;
            my $id = strftime("%Y%m%dT%H%M%SZ", gmtime $start) . "-s";
            my $at = strftime("%Y-%m-%dT%H:%M:%SZ", gmtime $start);
            my $ended = strftime("%Y-%m-%dT%H:%M:%SZ", gmtime($start + 30));
            mkdir "$runs/$id", 0700 or die "$runs/$id: $!";
            open(my $out, ">", "$runs/$id/run.json") or die "$runs/$id/run.json: $!";
            print $out qq({"schemaVersion": 1, "id": "$id", "jobId": "$job", "trigger": "scheduled", "scheduledFor": "$at", ) .
                qq("startedAt": "$at", "endedAt": "$ended", "pid": 4242, "outcome": {"kind": "succeeded", "summary": "Posted the summary."}, ) .
                qq("agent": "claude", "model": null, "effort": null, "sessionId": "session-$i", "costUSD": 0.01}\n);
            close($out);
        }' "$1/runs/$2" "$2" "$3" "$4" "$5" || { echo "FAIL writing the runs of $2"; exit 1; }
    armed=$(perl -MPOSIX=strftime -e 'print strftime("%Y-%m-%dT%H:%M:%SZ", gmtime(shift))' $(($5 - $3 * $4 - 60)))
    perl -0pi -e "s/\"armedAt\"\\s*:\\s*\"[^\"]*\"/\"armedAt\": \"$armed\"/" "$1/jobs/$2/job.json"
}

# At the start of every minute, a run of job $2 in home $1 written as the runner writes it.
runs_every_minute() {
    perl -MFcntl=F_SETLK,F_WRLCK,F_UNLCK,SEEK_SET,O_RDWR,O_CREAT -MPOSIX=strftime -e '
        my ($runs, $job) = @ARGV;
        sub record {
            my ($dir, $text) = @_;
            open(my $out, ">", "$dir/.run.json.$$.tmp") or die "$dir: $!";
            print $out $text;
            close($out);
            rename("$dir/.run.json.$$.tmp", "$dir/run.json") or die "$dir/run.json: $!";
        }
        sysopen(my $lock, "$runs/.lock", O_RDWR | O_CREAT, 0600) or die "$runs/.lock: $!";
        for (my $n = 1; ; $n++) {
            my $start = (int(time / 60) + 1) * 60;
            sleep 1 while time < $start;
            my $id = strftime("%Y%m%dT%H%M%SZ", gmtime $start) . "-s";
            my $at = strftime("%Y-%m-%dT%H:%M:%SZ", gmtime $start);
            mkdir "$runs/$id", 0700 or die "$runs/$id: $!";
            my $request = pack("q q l s s", 0, 0, 0, F_WRLCK, SEEK_SET);
            fcntl($lock, F_SETLK, $request) or die "lock: $!";
            my $head = qq({"schemaVersion": 1, "id": "$id", "jobId": "$job", "trigger": "scheduled", "scheduledFor": "$at", "startedAt": "$at", );
            record("$runs/$id", $head . qq("endedAt": null, "pid": $$, "outcome": null, "agent": "claude", "model": null, "effort": null, ) .
                qq("sessionId": null, "costUSD": null}\n));
            sleep 20;
            my $ended = strftime("%Y-%m-%dT%H:%M:%SZ", gmtime);
            record("$runs/$id", $head . qq("endedAt": "$ended", "pid": $$, "outcome": {"kind": "succeeded", "summary": "Posted the summary."}, ) .
                qq("agent": "claude", "model": null, "effort": null, "sessionId": "session-new-$n", "costUSD": 0.01}\n));
            $request = pack("q q l s s", 0, 0, 0, F_UNLCK, SEEK_SET);
            fcntl($lock, F_SETLK, $request) or die "unlock: $!";
        }' "$1/runs/$2" "$2" &
    writers="$writers $!"
}

now() {
    perl -MTime::HiRes=time -e 'printf "%.3f\n", time'
}

# The CPU seconds of process $1 and of the children that it ended, which ps leaves out.
cpu_seconds() {
    python3 -c '
import ctypes, sys
class Usage(ctypes.Structure):
    _fields_ = [("uuid", ctypes.c_uint8 * 16)] + [(name, ctypes.c_uint64) for name in (
        "user", "system", "idle_wakeups", "interrupt_wakeups", "pageins", "wired", "resident", "footprint", "start", "exit",
        "child_user", "child_system")]
class Timebase(ctypes.Structure):
    _fields_ = [("numer", ctypes.c_uint32), ("denom", ctypes.c_uint32)]
timebase = Timebase()
ctypes.CDLL("/usr/lib/libSystem.dylib").mach_timebase_info(ctypes.byref(timebase))
usage = Usage()
if ctypes.CDLL("/usr/lib/libproc.dylib").proc_pid_rusage(int(sys.argv[1]), 1, ctypes.byref(usage)) != 0:
    sys.exit(1)
ticks = usage.user + usage.system + usage.child_user + usage.child_system
print("%.3f" % (ticks * timebase.numer / timebase.denom / 1e9))
' "$1"
}

footprint_bytes() {
    footprint --format bytes --noCategories -p "$1" 2>/dev/null | awk -v key="$2:" '$1 == key { print $2 }'
}

mb() {
    echo "scale=1; $1 / 1048576" | bc -l
}

failures=0

# Starts the app on home $2 with user home $3, waits 10 s, samples every 10 s for 5 minutes, and judges case $1.
measure() {
    JUGI_HOME="$2" CFFIXED_USER_HOME="$3" "$menu" --dump-state >"$work/state.json"
    look=$(plutil -extract look raw -o - "$work/state.json" 2>/dev/null)
    if [ "$look" != normal ]; then
        echo "FAIL $1: the home shows the $look look, not normal, so it is not 10 idle jobs with a healthy scheduler"
        failures=$((failures + 1))
        return
    fi
    busy=""
    case $1 in
    growing) busy=busy-1 ;;
    growing2) busy="busy-1 busy-2" ;;
    esac
    counts=""
    for job in $busy; do
        counts="$counts $job:$(ls "$2/runs/$job" | wc -l | xargs)"
        runs_every_minute "$2" "$job"
    done
    echo "Case $1: $(ls "$2/jobs" | wc -l | xargs) jobs, $(find "$2/runs" -name run.json 2>/dev/null | wc -l | xargs) run records."
    echo "Load averages at start: $(sysctl -n vm.loadavg | tr -d '{}' | xargs)."
    slept=$(sysctl -n kern.sleeptime)
    JUGI_HOME="$2" CFFIXED_USER_HOME="$3" "$menu" </dev/null >"$work/app.log" 2>&1 &
    app=$!
    sleep 10
    start_cpu=$(cpu_seconds "$app") || { echo "FAIL $1: proc_pid_rusage gave no CPU time for the app"; exit 1; }
    start_time=$(now)
    peak=0
    samples=0
    for i in $(seq 1 30); do
        sleep 10
        if ! kill -0 "$app" 2>/dev/null; then
            echo "FAIL $1: the app exited during sample $i"
            cat "$work/app.log"
            exit 1
        fi
        bytes=$(footprint_bytes "$app" phys_footprint)
        cpu=$(cpu_seconds "$app")
        samples=$((samples + 1))
        [ "${bytes:-0}" -gt "$peak" ] && peak=$bytes
        echo "sample $i: footprint $(mb "${bytes:-0}") MB, CPU time $cpu s"
    done
    end_cpu=$(cpu_seconds "$app") || { echo "FAIL $1: proc_pid_rusage gave no CPU time for the app"; exit 1; }
    end_time=$(now)
    peak_reported=$(footprint_bytes "$app" phys_footprint_peak)
    mean=$(echo "scale=3; ($end_cpu - $start_cpu) * 100 / ($end_time - $start_time)" | bc -l)
    for count in $counts; do
        echo "New runs of ${count%%:*} during the case: $(($(ls "$2/runs/${count%%:*}" | wc -l) - ${count#*:}))."
    done
    for pid in $writers; do
        if ! kill "$pid" 2>/dev/null; then
            echo "FAIL $1: a process that writes a run every minute stopped early"
            failures=$((failures + 1))
        fi
        wait "$pid" 2>/dev/null
    done
    writers=""
    echo "Samples: $samples over $(printf '%.0f' "$(echo "$end_time - $start_time" | bc -l)") s after a 10 s warm-up."
    echo "Peak footprint of the samples: $(mb "$peak") MB. phys_footprint_peak since the app started: $(mb "${peak_reported:-0}") MB."
    echo "Mean CPU over the window: $(printf '%.3f' "$mean")% ($(printf '%.2f' "$(echo "$end_cpu - $start_cpu" | bc -l)") s of CPU time)."
    echo "Load averages at end: $(sysctl -n vm.loadavg | tr -d '{}' | xargs)."
    kill "$app"
    wait "$app" 2>/dev/null
    if kill -0 "$app" 2>/dev/null; then
        echo "FAIL $1: the app is still alive after kill"
        failures=$((failures + 1))
    fi
    app=""
    # While the Mac sleeps the app cannot run but the window's clock goes on, so the mean CPU would come out too low.
    if [ "$(sysctl -n kern.sleeptime)" != "$slept" ]; then
        echo "FAIL $1: the Mac went to sleep during the case, so its numbers do not count"
        failures=$((failures + 1))
    fi
    if [ "$(echo "$peak > 50 * 1048576" | bc -l)" = 1 ]; then
        echo "FAIL $1: peak footprint $(mb "$peak") MB is above 50 MB"
        failures=$((failures + 1))
    else
        echo "PASS $1: peak footprint $(mb "$peak") MB is at most 50 MB"
    fi
    limit=0.5
    [ "$1" = growing2 ] && limit=0.35
    if [ "$(echo "$mean > $limit" | bc -l)" = 1 ]; then
        echo "FAIL $1: mean CPU $(printf '%.3f' "$mean")% is above $limit%"
        failures=$((failures + 1))
    else
        echo "PASS $1: mean CPU $(printf '%.3f' "$mean")% is at most $limit%"
    fi
}

echo "Machine: $(sysctl -n hw.model), macOS $(sw_vers -productVersion), $(sysctl -n hw.ncpu) cores ($(sysctl -n hw.perflevel0.physicalcpu 2>/dev/null || echo '?') performance)."
for name in $cases; do
    case $name in
    plain)
        home="$work/plain/home"
        for i in $(seq 1 10); do add "$home" "job-$i" "Job $i" --daily "$(printf '%02d:00' $((i + 6)))"; done
        ;;
    history | growing | growing2)
        home="$work/history/home"
        if [ ! -d "$home" ]; then
            add "$home" busy-1 "Busy 1" --cron "* * * * *"
            add "$home" busy-2 "Busy 2" --cron "* * * * *"
            for i in $(seq 3 10); do add "$home" "hourly-$i" "Hourly $i" --hourly; done
            mkdir -m 700 "$home/runs"
            end=$(($(date +%s) / 60 * 60))
            started=$(now)
            write_runs "$home" busy-1 43200 60 "$end" &
            first=$!
            write_runs "$home" busy-2 43200 60 "$end" &
            second=$!
            for i in $(seq 3 10); do write_runs "$home" "hourly-$i" 720 3600 $((end / 3600 * 3600)); done
            wait "$first" && wait "$second" || exit 1
            echo "Wrote $(find "$home/runs" -name run.json | wc -l | xargs) run records in $(printf '%.0f' "$(echo "$(now) - $started" | bc -l)") s."
        fi
        ;;
    esac
    user="$(dirname "$home")/user"
    [ -d "$user" ] || healthy "$home" "$user"
    measure "$name" "$home" "$user"
done
[ "$failures" -eq 0 ]
