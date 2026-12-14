#!/bin/sh
# Live check for P2: add, pause, resume, show, and rm, read back through `jugi list --json` and `jugi show`.
# Runs against a fresh temporary JUGI_HOME, so it never touches ~/.jugi.
set -u

root=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export JUGI_HOME="$work/home"
failures=0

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

list() {
    "$jugi" list --json >"$work/list.json" 2>>"$work/output.log"
}

field() {
    plutil -extract "$1" raw -o - "$work/list.json" 2>/dev/null
}

is_equal() {
    [ "$1" = "$2" ]
}

# True when $1 is a UTC time within the next 25 hours whose local time is $2 (HH:MM).
is_next_local_time() {
    seconds=$(date -j -u -f "%Y-%m-%dT%H:%M:%SZ" "$1" +%s 2>/dev/null) || return 1
    now=$(date +%s)
    [ "$seconds" -gt "$now" ] && [ "$seconds" -le $((now + 90000)) ] && [ "$(date -r "$seconds" +%H:%M)" = "$2" ]
}

if quiet swift build --package-path "$root" -c release --product jugi; then
    echo "PASS release build"
else
    echo "FAIL release build"
    cat "$work/output.log"
    exit 1
fi
jugi="$(swift build --package-path "$root" -c release --show-bin-path)/jugi"

check "add exits 0" quiet "$jugi" add live-check --daily 09:00 --cwd "$work" --prompt "Say hello."
check "after add, list exits 0" list
check "after add, the status is idle" is_equal "$(field 0.status.kind)" idle
check "after add, the next fire time is the next 09:00 local" is_next_local_time "$(field 0.status.nextFireAt)" 09:00

check "pause exits 0" quiet "$jugi" pause live-check
check "after pause, list exits 0" list
check "after pause, the status is paused" is_equal "$(field 0.status.kind)" paused

check "resume exits 0" quiet "$jugi" resume live-check
check "after resume, list exits 0" list
check "after resume, the status is idle" is_equal "$(field 0.status.kind)" idle
check "after resume, the next fire time is the next 09:00 local" is_next_local_time "$(field 0.status.nextFireAt)" 09:00

check "rm exits 0" quiet "$jugi" rm live-check
check "after rm, list exits 0" list
check "after rm, no job is listed" is_equal "$(cat "$work/list.json")" "[]"

check "add with extra arguments exits 0" quiet "$jugi" add show-check --hourly --cwd "$work" --prompt "Say hello." \
    --extra-arg --verbose --extra-arg "two words"
unreadable="$JUGI_HOME/runs/show-check/20261208T010000Z-s/run.json"
mkdir -p "$(dirname "$unreadable")" && printf '{' >"$unreadable"
"$jugi" show show-check >"$work/show.out" 2>"$work/show.err"
shown=$?
check "show with an unreadable run record exits 1" is_equal "$shown" 1
check "show still prints the job" grep -q "^show-check: show-check$" "$work/show.out"
check "show quotes an extra argument that has a space" grep -qF -- "--verbose 'two words'" "$work/show.out"
check "show names the unreadable file" grep -qF -- "$unreadable" "$work/show.err"
check "rm of the job with the unreadable record exits 0" quiet "$jugi" rm show-check
check "after that rm, list exits 0" list
check "after that rm, no job is listed" is_equal "$(cat "$work/list.json")" "[]"

"$jugi" add shortcut-check --cron @daily --cwd "$work" --prompt "Say hello." >/dev/null 2>"$work/shortcut.err"
refused=$?
check "add with a cron shortcut exits 1" is_equal "$refused" 1
check "the error points to --daily" grep -qF -- "--daily HH:MM" "$work/shortcut.err"

if [ "$failures" -gt 0 ]; then
    echo "$failures check(s) failed. Output of the jugi commands:"
    cat "$work/output.log"
    exit 1
fi
echo "All checks passed."
