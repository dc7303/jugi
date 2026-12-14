#!/bin/sh
# Live checks for the runs of a paused job. A person pauses a job and starts it with jugi run, as with Run now in the
# app, and a fake Claude Code reports a login block. jugi list, jugi show, jugi doctor, and the app say that the job
# needs attention and that it stays paused. jugi resume clears the block, and the job still names the blocked run as its
# last run. Another blocked run needs attention again, and a pause clears it while the job keeps its last run. No real
# agent starts and no tick runs. The app only prints what it would show, with JugiMenu --dump-state, and draws it with
# JugiMenu --render, so no window opens. Runs against a fresh temporary home, with a user home of its own in
# CFFIXED_USER_HOME, so it never changes ~/.jugi or ~/Library/LaunchAgents. Set JUGI and MENU to a jugi and a JugiMenu
# binary to check those instead of a release build of this checkout. Pass a folder to keep the pictures there.
set -u

root=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
trap 'exit 130' INT TERM HUP
renders=${1:-$work/renders}
export JUGI_HOME="$work/home" CFFIXED_USER_HOME="$work/user"
mkdir -p "$work/bin" "$work/cwd" "$work/user"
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

is_equal() {
    [ "$1" = "$2" ]
}

# Usage: starts_and_ends <text> <start> <end>
starts_and_ends() {
    case $1 in "$2"*"$3") ;; *) return 1 ;; esac
}

# Prints nothing when the value is missing or null.
field() {
    plutil -extract "$2" raw -o - "$1" 2>/dev/null
}

# The value at a key path in what JugiMenu --dump-state printed last.
state() {
    field "$work/state.json" "$1"
}

# Usage: app_row <key> [raw | json] — runs JugiMenu --dump-state, and prints the number of watch-job's row from 0 and
# the value at the key in that row, such as "0 Blocked today 09:32 · Paused".
app_row() {
    "$menu" --dump-state >"$work/state.json" 2>>"$work/output.log"
    row=0
    while [ "$(state "rows.$row.id")" != watch-job ] && [ "$row" -lt 2 ]; do row=$((row + 1)); done
    echo "$row $(plutil -extract "rows.$row.$1" "${2:-raw}" -o - "$work/state.json" 2>/dev/null)"
}

# Runs jugi list --json, and prints the values at the key paths on one line. digest-job is 0 and watch-job is 1.
listed() {
    "$jugi" list --json >"$work/list.json" 2>>"$work/output.log"
    values=""
    for key in "$@"; do values="$values${values:+ }$(field "$work/list.json" "$key")"; done
    echo "$values"
}

# The local hour and minute when the run ended that watch-job needs attention for.
block_time() {
    date -r "$(date -j -u -f %Y-%m-%dT%H:%M:%SZ "$(listed 1.status.endedAt)" +%s)" +%H:%M
}

# The line of jugi show watch-job that says its status.
show_line() {
    "$jugi" show watch-job 2>>"$work/output.log" | sed -n 2p
}

# The cells of the job's line in jugi list, joined by |.
list_line() {
    "$jugi" list 2>>"$work/output.log" | grep "^$1 " | sed -E 's/ {2,}/|/g'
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

# Stands in for Claude Code: logged in, and reports what $REPORT_FILE holds.
cat >"$work/bin/claude" <<'EOF'
#!/bin/sh
if [ "$1" = auth ]; then echo '{"loggedIn": true}'; exit 0; fi
cat >/dev/null
cat "$REPORT_FILE"
EOF
chmod +x "$work/bin/claude"
# Usage: report <outcome> <blocked_reason> <blocked_on> <summary>
report() {
    printf '{"type":"result","is_error":false,"terminal_reason":"completed","result":"done","session_id":"s",'
    printf '"total_cost_usd":0.01,"structured_output":{"outcome":"%s","blocked_reason":"%s","blocked_on":"%s","summary":"%s"}}\n' "$@"
}
report blocked authentication "GitHub CLI" "gh asked for gh auth login." >"$work/blocked.json"
report completed none "" "Wrote the digest." >"$work/done.json"

# Two hourly jobs that no tick starts. digest-job has run and is paused. watch-job sorts after it by id, so the app
# puts it first only when it needs attention.
for job in digest-job:done watch-job:blocked; do
    quiet "$jugi" add "${job%%:*}" --hourly --cwd "$work/cwd" --prompt "Summarize the notes." \
        --env "PATH=$work/bin:/usr/bin:/bin" --env "REPORT_FILE=$work/${job#*:}.json" || check "jugi add ${job%%:*}" false
done
quiet "$jugi" run digest-job || check "jugi run digest-job" false
quiet "$jugi" pause digest-job

"$jugi" pause watch-job >"$work/pause.out" 2>&1
check "jugi pause watch-job exits 0 and says how to resume it" is_equal "$? $(cat "$work/pause.out")" \
    "0 Paused watch-job. Run jugi resume watch-job to turn it back on."
quiet "$jugi" run watch-job
check "jugi run of the paused job runs it, and the run ends blocked with exit code 2" is_equal "$?" 2
first=$("$jugi" runs watch-job 2>>"$work/output.log" | sed -n 2p | cut -d " " -f 1)

check "jugi list: the blocked job needs attention and is paused, and its last run is the block" is_equal \
    "$(list_line watch-job)" "watch-job|needs attention, paused|-|blocked on GitHub CLI (authentication)|claude"
check "jugi list: the job that ran and was then paused shows its last run" is_equal \
    "$(list_line digest-job)" "digest-job|paused|-|succeeded|claude"
check "jugi list --json: the blocked job is not enabled, and its status is needsAttention for its run" is_equal \
    "$(listed 1.id 1.enabled 1.status.kind 1.status.runId)" "watch-job false needsAttention $first"
check "jugi list --json: the paused job that ran has its last run" is_equal \
    "$(listed 0.id 0.status.kind 0.status.lastRun.outcome.kind)" "digest-job paused succeeded"
check "jugi show: the job needs attention for the block, and it is paused" starts_and_ends "$(show_line)" \
    "Needs attention: run $first was blocked on GitHub CLI (authentication): gh asked for gh auth login." \
    " It is paused. Run jugi resume watch-job to turn it back on."
"$jugi" doctor >"$work/doctor.out" 2>>"$work/output.log"
check "jugi doctor exits 1 and fails the paused job for the block" sh -c '[ "$1" = 1 ] && grep -q "$2" "$3"' - "$?" \
    "^FAIL  *job watch-job  *Run $first was blocked on GitHub CLI (authentication): " "$work/doctor.out"
check "the app: the paused job comes first and needs attention for its block, and so does the icon" is_equal \
    "$(app_row mark) $(state look) | $(state rows.0.block.headline) | $(state rows.0.block.run)" \
    "0 attention attention | GitHub CLI: login needed | $first"
check "the app: the row says when the run was blocked and that the job is paused" is_equal \
    "$(app_row line)" "0 Blocked today $(block_time) · Paused"
check "the app: the row offers Resume in place of Pause" \
    starts_and_ends "$(app_row actions json)" '0 ["Run now","Resume","Edit…",' '"Delete…"]'
check "the app: the paused job that ran says its last run" is_equal \
    "$(state rows.1.id) $(state rows.1.line)" "digest-job Paused · Last run succeeded"
quiet "$menu" --render "$renders/attention"
check "JugiMenu --render draws the panel and the blocked row of the paused job, closed and open" \
    sh -c 'cd "$1" && [ -s panel.png ] && [ -s row-block.png ] && [ -s row-block-open.png ]' - "$renders/attention"

quiet "$jugi" resume watch-job
check "after jugi resume: the app's row has no block and names the blocked run as the last run" \
    starts_and_ends "$(app_row line)" "0 Next run " " · Last run was blocked"
check "after jugi resume: jugi list shows the job idle with the blocked run as its last run" is_equal \
    "$(list_line watch-job | cut -d "|" -f 2,4)" "idle|blocked on GitHub CLI (authentication)"
check "after jugi resume: jugi show says the job is idle and names the blocked run as its last run" \
    starts_and_ends "$(show_line)" "Idle. Next run: " ". Last run $first blocked on GitHub CLI (authentication)."
"$jugi" doctor >"$work/doctor.out" 2>>"$work/output.log"
check "after jugi resume: jugi doctor no longer fails the job" sh -c '! grep -q "^FAIL  *job watch-job " "$1"' - "$work/doctor.out"

quiet "$jugi" run watch-job
check "another run of the job ends blocked with exit code 2" is_equal "$?" 2
second=$("$jugi" runs watch-job 2>>"$work/output.log" | sed -n 2p | cut -d " " -f 1)
check "the app: the newer block needs attention again, and the enabled job's runs are on hold" is_equal \
    "$(app_row line) | $(state rows.0.block.run)" "0 Blocked today $(block_time) · Runs are on hold | $second"

quiet "$jugi" pause watch-job
check "after jugi pause: the app's row is paused and names the newer block as the last run" is_equal \
    "$(app_row line) $(state look)" "1 Paused · Last run was blocked normal"
check "after jugi pause: jugi show says the job is paused and names the newer block as its last run" is_equal \
    "$(show_line)" "Paused. Run jugi resume watch-job to turn it back on. Last run $second blocked on GitHub CLI (authentication)."
quiet "$menu" --render "$renders/paused"
check "JugiMenu --render draws the panel with both paused jobs and their last runs" test -s "$renders/paused/panel.png"

[ "$failures" = 0 ] || {
    echo "Output of the commands that the checks ran:"
    cat "$work/output.log"
    exit 1
}
[ $# -eq 0 ] || echo "Pictures: $renders/attention and $renders/paused"
