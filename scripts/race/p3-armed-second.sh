#!/bin/zsh
# Adds a job and runs it at once, then resumes the job and runs it at once, ROUNDS times each (30 by default).
# Each run blocks at the agent's login check, so without a wait it would end in the second in which the job was
# armed, which status ignores. The check passes when the job needs attention after every run. A fake claude that
# the job's env puts first on PATH answers the login check, so nothing makes a model call. Runs against a fresh
# temporary JUGI_HOME, so it never touches ~/.jugi.
# Usage: p3-armed-second.sh [jugi binary]. Without a binary, it builds the release binary of this checkout.
set -u
zmodload zsh/datetime

root=${0:A:h:h:h}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export JUGI_HOME=$work/home
umask 077
rounds=${ROUNDS:-30}

if (( $# > 0 )); then
    jugi=${1:A}
else
    swift build --package-path "$root" -c release --product jugi >"$work/build.log" 2>&1 || { cat "$work/build.log"; echo "FAIL release build"; exit 1 }
    jugi=$(swift build --package-path "$root" -c release --show-bin-path)/jugi
fi

mkdir -p "$work/bin" "$work/cwd"
cat >"$work/bin/claude" <<'EOF'
#!/bin/sh
# Not logged in, so every run blocks at its login check, before an agent would start.
if [ "$1" = auth ]; then echo '{"loggedIn": false}'; exit 1; fi
exit 1
EOF
chmod 755 "$work/bin/claude"
echo "Binary: $jugi"
echo "Machine: $(sysctl -n hw.ncpu) cores, load averages $(sysctl -n vm.loadavg | tr -d '{}' | xargs)."

field() {
    plutil -extract "$2" raw -o - "$1" 2>/dev/null
}

add() {
    "$jugi" add j --hourly --cwd "$work/cwd" --prompt "Armed second check." --env "PATH=$work/bin:/usr/bin:/bin" >/dev/null
}

# Sleeps until 20 ms after the next second starts, so that the change and the run's block can fall in one second.
next_second() {
    local now=$EPOCHREALTIME
    sleep $(( ${now%.*} + 1.02 - now ))
}

failures=0
for phase in add resume; do
    attention=0 same=0 times=()
    if [[ $phase == resume ]]; then
        add || { echo "FAIL add before the resume rounds"; exit 1 }
    fi
    for i in {1..$rounds}; do
        next_second
        start=$EPOCHREALTIME
        if [[ $phase == add ]]; then add; else "$jugi" resume j >/dev/null; fi || { echo "FAIL $phase in round $i"; failures=$(( failures + 1 )); continue }
        "$jugi" run j --json >"$work/run.json" 2>"$work/run.err"
        printf -v ms '%.0f' $(( (EPOCHREALTIME - start) * 1000 ))
        times+=$ms
        "$jugi" show j --json >"$work/show.json" 2>>"$work/run.err"
        armed=$(field "$JUGI_HOME/jobs/j/job.json" armedAt)
        started=$(field "$work/run.json" startedAt)
        ended=$(field "$work/run.json" endedAt)
        kind=$(field "$work/run.json" outcome.kind)
        state=$(field "$work/show.json" status.kind)
        [[ $ended == $armed ]] && same=$(( same + 1 ))
        line="$phase round $i: armed $armed, run $started to $ended, $kind, status $state, $phase to the run's end $ms ms"
        if [[ $kind == blocked && $state == needsAttention ]]; then
            attention=$(( attention + 1 ))
            echo "PASS $line"
        else
            echo "FAIL $line"
            cat "$work/run.err"
            failures=$(( failures + 1 ))
        fi
        if [[ $phase == add ]]; then "$jugi" rm j >/dev/null || { echo "FAIL rm in round $i"; exit 1 }; fi
    done
    sorted=(${(on)times})
    echo "$phase: the job needed attention after $attention of $rounds runs. $same runs ended in the second in which the job was armed. From the $phase to the run's end: ${sorted[1]} to ${sorted[-1]} ms."
done
echo "Load averages at the end: $(sysctl -n vm.loadavg | tr -d '{}' | xargs)."
(( failures == 0 ))
