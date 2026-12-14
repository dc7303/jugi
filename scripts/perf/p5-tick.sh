#!/bin/zsh
# Times the release `jugi tick` over 50 jobs and 2,000 run records with nothing due, and fails when the median exceeds
# 250 ms. Then times, with no limit, a tick over one job that needs attention and has 44,640 run records. Runs against
# fresh temporary homes, so it never touches ~/.jugi.
set -u
zmodload zsh/datetime
zmodload -F zsh/files b:zf_mkdir

root=${0:A:h:h:h}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
umask 077
# strftime writes local time, and run ids are in UTC.
export TZ=UTC

swift build --package-path "$root" -c release --product jugi >"$work/build.log" 2>&1 || { cat "$work/build.log"; echo "FAIL release build"; exit 1 }
jugi=$(swift build --package-path "$root" -c release --show-bin-path)/jugi

blocked='{"kind": "blocked", "reason": "authentication", "on": "GitHub CLI", "detail": "gh asked for gh auth login"}'
succeeded='{"kind": "succeeded", "summary": "Posted the report."}'
precheck_that_stops_a_run_before_the_agent='exit 1'

add_run() {
    local id fire started ended
    strftime -s id '%Y%m%dT%H%M%SZ-s' $3
    strftime -s fire '%Y-%m-%dT%H:%M:%SZ' $3
    strftime -s started '%Y-%m-%dT%H:%M:%SZ' $(( $3 + 4 ))
    strftime -s ended '%Y-%m-%dT%H:%M:%SZ' $(( $3 + 40 ))
    zf_mkdir -p $1/runs/$2/$id
    printf '{"schemaVersion": 1, "id": "%s", "jobId": "%s", "trigger": "scheduled", "scheduledFor": "%s", "startedAt": "%s", "endedAt": "%s", "pid": null, "outcome": %s, "agent": "claude", "model": null, "effort": null, "sessionId": null, "costUSD": null}\n' \
        $id $2 $fire $started $ended $4 >$1/runs/$2/$id/run.json
}

arm_at() {
    local stamp
    strftime -s stamp '%Y-%m-%dT%H:%M:%SZ' $3
    sed -i '' "s/\"armedAt\": \"[^\"]*\"/\"armedAt\": \"$stamp\"/" $1/jobs/$2/job.json
}

add_job() {
    JUGI_HOME=$1 $jugi add $2 "${@:3}" --cwd "$work" --precheck $precheck_that_stops_a_run_before_the_agent \
        --prompt "Benchmark job." >/dev/null || { echo "FAIL add $2"; exit 1 }
}

count_runs() {
    find $1/runs -name run.json | wc -l | tr -d ' '
}

minute=$(( EPOCHSECONDS / 60 * 60 ))
# The daily jobs fired an hour or two ago and fire next in about 22 hours, so none comes due while the script runs.
daily=$(( EPOCHSECONDS / 3600 * 3600 - 3600 ))
strftime -s daily_at '%H:%M' $daily

home=$work/home
for n in {01..50}; do
    job=bench-$n
    # The newest run of an idle or paused job is the claim of its latest fire time. That of a job that needs
    # attention is blocked, and its latest fire time is not claimed, so the tick reads its runs.
    if (( n <= 45 )); then
        add_job $home $job --daily $daily_at
        for k in {0..39}; do add_run $home $job $(( daily - k * 3600 )) $succeeded; done
        (( n > 40 )) && { JUGI_HOME=$home $jugi pause $job >/dev/null || exit 1 }
        arm_at $home $job $(( daily - 41 * 3600 ))
    else
        add_job $home $job --cron '* * * * *'
        add_run $home $job $(( minute - 60 )) $blocked
        for k in {2..40}; do add_run $home $job $(( minute - k * 60 )) $succeeded; done
        arm_at $home $job $(( minute - 41 * 60 ))
    fi
done

big=$work/big
generated=$EPOCHREALTIME
add_job $big attention --cron '* * * * *' --history-days 40
add_run $big attention $(( minute - 60 )) $blocked
for k in {2..44640}; do add_run $big attention $(( minute - k * 60 )) $succeeded; done
arm_at $big attention $(( minute - 44641 * 60 ))
printf -v took '%.0f' $(( EPOCHREALTIME - generated ))
echo "Homes: 50 jobs with $(count_runs $home) run records, and 1 job with $(count_runs $big) run records written in $took s."
echo "Machine: $(sysctl -n hw.ncpu) cores, load averages $(sysctl -n vm.loadavg | tr -d '{}' | xargs) at the start."

time_ms() {
    local start=$EPOCHREALTIME
    "$@" >$work/tick.json 2>$work/tick.err
    local code=$?
    printf -v elapsed '%.1f' $(( (EPOCHREALTIME - start) * 1000 ))
    return $code
}

summary() {
    local sorted=(${(on)@})
    echo "median ${sorted[3]} ms, range ${sorted[1]} to ${sorted[5]} ms"
}

checked() {
    local claimed=$(grep -c '"kind": "claimed"' $work/tick.json)
    local paused=$(grep -c '"kind": "paused"' $work/tick.json)
    local attention=$(grep -c '"kind": "needsAttention"' $work/tick.json)
    local started=$(grep -c '"pid": [0-9]' $work/tick.json)
    local problems=$(grep -c '"problems": \[\]' $work/tick.json)
    found="exit $1, decisions: $claimed claimed, $paused paused, $attention needsAttention; $started runs started"
    (( $1 == 0 && claimed == $2 && paused == $3 && attention == $4 && started == 0 && problems == 1 ))
}

failures=0
sample() {
    local name=$1 i=$2 claimed=$3 paused=$4 attention=$5
    shift 5
    time_ms "$@"
    if checked $? $claimed $paused $attention; then
        echo "PASS $name $i: $elapsed ms, $found"
    else
        echo "FAIL $name $i: $elapsed ms, $found"
        cat $work/tick.err
        failures=$(( failures + 1 ))
    fi
}

# One untimed run first, so the first sample does not pay for loading a freshly built binary.
JUGI_HOME=$work/empty $jugi tick --json >/dev/null

steady=() floor=() daily_pass=() big_steady=() big_daily=()
for i in {1..5}; do
    JUGI_HOME=$work/empty time_ms $jugi tick --json
    floor+=$elapsed
    rm -f $home/scheduler/retention
    JUGI_HOME=$home sample "first tick of the day" $i 40 5 5 $jugi tick --json
    daily_pass+=$elapsed
    JUGI_HOME=$home sample "tick" $i 40 5 5 $jugi tick --json
    steady+=$elapsed
    rm -f $big/scheduler/retention
    JUGI_HOME=$big sample "first tick of the day over 44,640 runs" $i 0 0 1 $jugi tick --json
    big_daily+=$elapsed
    JUGI_HOME=$big sample "tick over 44,640 runs" $i 0 0 1 $jugi tick --json
    big_steady+=$elapsed
done
if [[ $(count_runs $home) != 2000 || $(count_runs $big) != 44640 ]]; then
    echo "FAIL the ticks changed the run records: $(count_runs $home) and $(count_runs $big) are left"
    failures=$(( failures + 1 ))
fi

echo "jugi tick, 50 jobs and 2,000 run records, nothing due: samples ${steady[*]} ms; $(summary $steady)."
echo "jugi tick on an empty home (process start and heartbeat): samples ${floor[*]} ms; $(summary $floor)."
echo "The first tick of the day, with the retention pass, on the same home: samples ${daily_pass[*]} ms; $(summary $daily_pass)."
echo "jugi tick, one job that needs attention with 44,640 run records: samples ${big_steady[*]} ms; $(summary $big_steady)."
echo "The first tick of the day on that home: samples ${big_daily[*]} ms; $(summary $big_daily)."
echo "Machine: load averages $(sysctl -n vm.loadavg | tr -d '{}' | xargs) at the end."
median=${${(on)steady}[3]}
if (( median > 250 )); then
    echo "FAIL median $median ms exceeds 250 ms"
    failures=$(( failures + 1 ))
else
    echo "PASS median $median ms is within 250 ms"
fi
(( failures == 0 ))
