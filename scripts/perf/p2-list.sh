#!/bin/zsh
# Times the release `jugi list` over 50 jobs and 2,000 run records and fails when the median exceeds 300 ms.
# Runs against a fresh temporary JUGI_HOME, so it never touches ~/.jugi.
set -u
zmodload zsh/datetime

root=${0:A:h:h:h}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export JUGI_HOME=$work/home
umask 077

swift build --package-path "$root" -c release --product jugi >"$work/build.log" 2>&1 || { cat "$work/build.log"; echo "FAIL release build"; exit 1 }
jugi=$(swift build --package-path "$root" -c release --show-bin-path)/jugi

blocked='{"kind": "blocked", "reason": "authentication", "on": "GitHub CLI", "detail": "gh asked for gh auth login"}'
succeeded='{"kind": "succeeded", "summary": "Posted the report."}'
for job in bench-{01..50}; do
    "$jugi" add $job --hourly --cwd "$work" --prompt "Benchmark job." >/dev/null || { echo "FAIL add $job"; exit 1 }
    # Start the job before the runs below, so the newest run decides its status.
    sed -i '' 's/"armedAt": "[^"]*"/"armedAt": "2026-10-01T00:00:00Z"/' $JUGI_HOME/jobs/$job/job.json
    folders=()
    for k in {0..39}; do
        printf -v stamp '2026-11-%02dT%02d:00' $(( 1 + k / 24 )) $(( k % 24 ))
        printf -v id '202611%02dT%02d0000Z-s' $(( 1 + k / 24 )) $(( k % 24 ))
        folders+=$JUGI_HOME/runs/$job/$id
    done
    mkdir -p $folders
    for k in {0..39}; do
        printf -v stamp '2026-11-%02dT%02d:00' $(( 1 + k / 24 )) $(( k % 24 ))
        outcome=$succeeded
        (( k == 39 && ${job#bench-} % 2 == 1 )) && outcome=$blocked
        printf '{"schemaVersion": 1, "id": "%s", "jobId": "%s", "trigger": "scheduled", "scheduledFor": "%s:00Z", "startedAt": "%s:04Z", "endedAt": "%s:40Z", "pid": null, "outcome": %s, "agent": "claude", "model": null, "effort": null, "sessionId": null, "costUSD": null}\n' \
            ${folders[k + 1]:t} $job $stamp $stamp $stamp $outcome >${folders[k + 1]}/run.json
    done
done
runs=$(find $JUGI_HOME/runs -name run.json | wc -l | tr -d ' ')
echo "Home: 50 jobs, $runs run records."
echo "Machine: $(sysctl -n hw.ncpu) cores, load averages $(sysctl -n vm.loadavg | tr -d '{}' | xargs)."

time_ms() {
    local start=$EPOCHREALTIME
    "$@" >$work/list.txt 2>$work/list.err
    local code=$?
    printf -v elapsed '%.1f' $(( (EPOCHREALTIME - start) * 1000 ))
    return $code
}

summary() {
    local sorted=(${(on)@})
    echo "median ${sorted[3]} ms, range ${sorted[1]} to ${sorted[5]} ms"
}

# One untimed run of each first, so the first sample does not pay for loading a freshly built binary.
JUGI_HOME=$work/empty $jugi list >/dev/null
$jugi list >/dev/null

failures=0
samples=()
floor=()
for i in {1..5}; do
    JUGI_HOME=$work/empty time_ms $jugi list
    floor+=$elapsed
    time_ms $jugi list
    code=$?
    samples+=$elapsed
    listed=$(( $(wc -l <$work/list.txt) - 1 ))
    attention=$(grep -c 'needs attention' $work/list.txt)
    lastSucceeded=$(grep -c 'succeeded' $work/list.txt)
    if (( code == 0 && listed == 50 && attention == 25 && lastSucceeded == 25 )); then
        echo "PASS sample $i: $elapsed ms, exit 0, 50 jobs listed (25 need attention, 25 last succeeded)"
    else
        echo "FAIL sample $i: $elapsed ms, exit $code, $listed jobs listed ($attention need attention, $lastSucceeded last succeeded)"
        cat $work/list.err
        failures=$(( failures + 1 ))
    fi
done

echo "jugi list, 50 jobs and $runs run records: samples ${samples[*]} ms; $(summary $samples)."
echo "jugi list, empty home (process start floor): samples ${floor[*]} ms; $(summary $floor)."
median=${${(on)samples}[3]}
if (( median > 300 )); then
    echo "FAIL median $median ms exceeds 300 ms"
    failures=$(( failures + 1 ))
else
    echo "PASS median $median ms is within 300 ms"
fi
(( failures == 0 ))
