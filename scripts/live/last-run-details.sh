#!/bin/sh
# Live checks for the box that says what went wrong in a job's last run. A precheck blocks the run of one job, and a fake
# Claude Code fails the run of another. While the blocked job needs attention, the app shows its block and does not offer
# Show what went wrong. After jugi pause and jugi resume clear the hold, and for the failed run, JugiMenu --dump-state
# offers the item and has the box's texts, and JugiMenu --render draws each row with the box open. No real agent starts
# and no tick runs. The app only prints what it would show, and draws it, so no window opens. Runs against a fresh
# temporary home, with a user home of its own in CFFIXED_USER_HOME, so it never changes ~/.jugi or ~/Library/LaunchAgents.
# Set JUGI and MENU to a jugi and a JugiMenu binary to check those instead of a release build of this checkout. Pass a
# folder to keep the pictures there.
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

# Runs JugiMenu --dump-state, which the next calls of row read.
dump() {
    "$menu" --dump-state >"$work/state.json" 2>>"$work/output.log"
}

# Usage: row <id> <key> [raw | json] — prints the value at the key in the job's row, or nothing when it is null.
row() {
    index=0
    while [ "$(plutil -extract "rows.$index.id" raw -o - "$work/state.json" 2>/dev/null)" != "$1" ] && [ "$index" -lt 2 ]; do
        index=$((index + 1))
    done
    plutil -extract "rows.$index.$2" "${3:-raw}" -o - "$work/state.json" 2>/dev/null
}

# Usage: ended <index> <key> — the local hour and minute of a time in jugi list --json.
ended() {
    "$jugi" list --json >"$work/list.json" 2>>"$work/output.log"
    date -r "$(date -j -u -f %Y-%m-%dT%H:%M:%SZ "$(plutil -extract "$1.status.$2" raw -o - "$work/list.json")" +%s)" +%H:%M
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

# Stands in for Claude Code: logged in, and failing each run after it starts a conversation, as an agent does when its
# service is overloaded.
cat >"$work/bin/claude" <<'EOF'
#!/bin/sh
if [ "$1" = auth ]; then echo '{"loggedIn": true}'; exit 0; fi
cat >/dev/null
echo '{"type":"system","subtype":"init","session_id":"fail-session"}'
echo 'Error: the service is overloaded.' >&2
exit 1
EOF
# Stands in for gh auth status after the login has expired.
cat >"$work/bin/gh-check" <<'EOF'
#!/bin/sh
echo 'github.com'
echo '  X Failed to log in to github.com account octo'
echo '  - To log in again, run: gh auth login'
exit 1
EOF
chmod +x "$work/bin/claude" "$work/bin/gh-check"
printed='github.com
  X Failed to log in to github.com account octo
  - To log in again, run: gh auth login'

# Two hourly jobs that no tick starts. check-job sorts before fail-job by id.
quiet "$jugi" add check-job --hourly --cwd "$work/cwd" --prompt "Summarize the notes." --env "PATH=$work/bin:/usr/bin:/bin" \
    --precheck gh-check || check "jugi add check-job" false
quiet "$jugi" add fail-job --hourly --cwd "$work/cwd" --prompt "Summarize the notes." --env "PATH=$work/bin:/usr/bin:/bin" \
    || check "jugi add fail-job" false
quiet "$jugi" run check-job
check "jugi run of the job whose precheck fails ends blocked with exit code 2" is_equal "$?" 2
quiet "$jugi" run fail-job
check "jugi run of the job whose agent fails ends with exit code 1" is_equal "$?" 1

dump
# The app that opens conversations on this Mac, which the row's Open last conversation names.
opener=$(plutil -extract terminals.opener raw -o - "$work/state.json" 2>/dev/null)
check "the app: the job that needs attention shows its block and has no box of its last run" is_equal \
    "$(row check-job mark) $(row check-job block.headline) | $(row check-job lastRun)" "attention Precheck failed | "
check "the app: the job that needs attention does not offer Show what went wrong" is_equal \
    "$(row check-job actions json)" '["Run now","Pause","Edit…","Show last run in Finder","Delete…"]'
check "the app: the failed run's row offers Show what went wrong, closed" is_equal \
    "$(row fail-job actions json) $(row fail-job lastRun.open)" \
    "[\"Run now\",\"Pause\",\"Edit…\",\"Open last conversation in $opener\",\"Copy command to open last conversation\",\"Show last run in Finder\",\"Show what went wrong\",\"Delete…\"] false"
check "the app: the failed run's box says the exit code and the message that the run recorded" is_equal \
    "$(row fail-job lastRun.text.headline) | $(row fail-job lastRun.text.explanation)" \
    "Failed with exit code 1 | claude exited with code 1 without a result. stderr.log ends with: Error: the service is overloaded."
check "the app: the failed run's box says when it ended, and offers its conversation and its folder" is_equal \
    "$(row fail-job lastRun.time) $(row fail-job lastRun.offersConversation) $(row fail-job lastRun.offersFolder)" \
    "Ended today $(ended 1 lastRun.endedAt) true true"

blocked_at=$(ended 0 endedAt)
quiet "$jugi" pause check-job
dump
check "after jugi pause: the row has no block, and offers Resume and Show what went wrong" is_equal \
    "$(row check-job line) | $(row check-job block) | $(row check-job actions json)" \
    'Paused · Last run was blocked |  | ["Run now","Resume","Edit…","Show last run in Finder","Show what went wrong","Delete…"]'
check "after jugi pause: the box has the attention box's headline and what the precheck printed" is_equal \
    "$(row check-job lastRun.text.headline)
$(row check-job lastRun.text.explanation)" "Precheck failed
$printed"
check "after jugi pause: the box has the precheck command and says when the run ended" is_equal \
    "$(row check-job lastRun.text.command) $(row check-job lastRun.time)" "gh-check Ended today $blocked_at"
quiet "$jugi" resume check-job
dump
check "after jugi resume: the idle row still offers the box of the blocked run" is_equal \
    "$(row check-job lastRun.text.headline) | $(row check-job actions json)" \
    'Precheck failed | ["Run now","Pause","Edit…","Show last run in Finder","Show what went wrong","Delete…"]'

quiet "$menu" --render "$renders"
check "JugiMenu --render draws the row of the blocked run and of the failed run with the box open" \
    sh -c 'cd "$1" && [ -s row-last-run-check-job.png ] && [ -s row-last-run-fail-job.png ]' - "$renders"

[ "$failures" = 0 ] || {
    echo "Output of the commands that the checks ran:"
    cat "$work/output.log"
    exit 1
}
[ $# -eq 0 ] || echo "Pictures: $renders"
