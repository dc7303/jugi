#!/bin/sh
# Live checks for the notifications of the menu bar app and its Start at login switch. A fake Claude Code reports a
# login block, so no real agent starts, and no scheduler is loaded into launchd. The app runs with --state-file, whose
# aid records what the app would post and what it would ask macOS in place of macOS's notification center and login
# items, so no notification shows, macOS asks no question, and the login items stay as they are. Runs against a fresh
# temporary home, with a user home of its own in CFFIXED_USER_HOME, so it never changes ~/.jugi,
# ~/Library/LaunchAgents, or the app's files in ~/Library/Application Support. It takes about four minutes, because
# the app waits two minutes before it says that automatic runs stopped working. Set JUGI and MENU to a jugi and a
# JugiMenu binary to check those instead of a release build of this checkout. Pass a folder to keep the pictures there.
set -u

root=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d)
app=""
cleanup() {
    if [ -n "$app" ]; then
        kill "$app" 2>/dev/null
        wait "$app" 2>/dev/null
    fi
    rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP
renders=${1:-$work/renders}
export JUGI_HOME="$work/home" CFFIXED_USER_HOME="$work/user"
# The app watches the folder of the launchd entry only when the folder exists as the app starts.
mkdir -p "$work/bin" "$work/cwd" "$work/user/Library/LaunchAgents"
files="$work/user/Library/Application Support/io.github.dc7303.jugi.menu"
state="$work/state.json"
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

# Prints nothing when the value is missing or null.
field() {
    plutil -extract "$2" raw -o - "$1" 2>/dev/null
}

now() {
    perl -MTime::HiRes=time -e 'printf "%.3f\n", time'
}

# Usage: wait_until <seconds> <command> [<argument> ...]
wait_until() {
    limit=$1
    shift
    start=$(now)
    until "$@"; do
        [ "$(echo "$(now) - $start > $limit" | bc -l)" = 1 ] && return 1
        sleep 0.1
    done
}

says() {
    [ "$(field "$state" "$1")" = "$2" ]
}

newest_run() {
    ls "$work/home/runs/watch-job" | tail -n 1
}

# Usage: each <key> <field> — prints the field of each item of the array at the key of the state file, one to a line.
each() {
    i=0
    while [ "$i" -lt "$(field "$state" "$1")" ]; do
        field "$state" "$1.$i${2:+.$2}"
        i=$((i + 1))
    done
}

# The ids of the notifications that the app would have posted, one to a line.
posted_ids() {
    each posted id
}

# Starts the app with the aid, on a state file of its own and with its standard input on a FIFO that the script
# writes through file descriptor 3.
start_app() {
    rm -f "$state" "$work/commands"
    mkfifo "$work/commands"
    "$menu" --state-file "$state" <"$work/commands" >>"$work/app.log" 2>&1 &
    app=$!
    exec 3>"$work/commands"
}

stop_app() {
    exec 3>&-
    kill "$app"
    wait "$app"
    app=""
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

# Stands in for Claude Code: logged in, and reports that the GitHub CLI asked for a login.
cat >"$work/bin/claude" <<'EOF'
#!/bin/sh
if [ "$1" = auth ]; then echo '{"loggedIn": true}'; exit 0; fi
cat >/dev/null
printf '{"type":"result","is_error":false,"terminal_reason":"completed","result":"done","session_id":"s",'
printf '"total_cost_usd":0.01,"structured_output":{"outcome":"blocked","blocked_reason":"authentication",'
printf '"blocked_on":"GitHub CLI","summary":"gh asked for gh auth login."}}\n'
EOF
chmod +x "$work/bin/claude"
quiet "$jugi" add watch-job --name "Watch job" --hourly --cwd "$work/cwd" --prompt "Summarize the notes." \
    --env "PATH=$work/bin:/usr/bin:/bin" || check "jugi add watch-job" false

"$menu" --dump-state >"$work/dump.json" 2>>"$work/output.log"
check "--dump-state shows notifications on, and null for what only macOS can say" sh -c \
    '[ "$(plutil -extract notifications raw -o - "$1")" = true ] && grep -q "^  \"notificationPermission\": null,\$" "$1" &&
        grep -q "^  \"openAtLogin\": null\$" "$1"' - "$work/dump.json"
quiet "$menu" --render "$renders/menu"
settings_pictures() {
    for picture in settings settings-notifications-refused settings-login-needs-approval settings-greyed-out settings-login-failed; do
        [ -s "$renders/menu/$picture.png" ] || return 1
    done
}
check "--render draws the Settings window, also with notifications refused, login waiting for approval, no notification center or login item, and login refused" \
    settings_pictures
check "--dump-state and --render leave no file of the app's own" test ! -e "$files"

start_app
# The look turns to attention once launchd answers, because the job is enabled while automatic runs are off.
started() {
    says notifications true && says notificationPermission notAsked && says openAtLogin notRegistered
}
check "the app starts with notifications on, and with what the aid says in place of macOS" wait_until 30 started
check "the app posts nothing and asks nothing before it has something to tell" is_equal \
    "$(field "$state" notifications) $(field "$state" posted) $(field "$state" permissionAsks)" "true 0 0"

# A blocked run tells once, with the job's name and the block's headline.
quiet "$jugi" run watch-job
check "jugi run watch-job ends blocked with exit code 2" is_equal "$?" 2
first=$(newest_run)
posted_one() {
    says posted 1
}
wait_until 10 posted_one
check "the blocked run posts one notification, after macOS asked the person once" is_equal \
    "$(field "$state" posted) $(field "$state" permissionAsks) $(field "$state" notificationPermission) $(field "$state" look)" \
    "1 1 allowed attention"
check "the notification names the job and the block, and its id names the run" is_equal \
    "$(field "$state" posted.0.id) | $(field "$state" posted.0.title) | $(field "$state" posted.0.body)" \
    "watch-job/$first | Watch job | GitHub CLI: login needed"
check "the app keeps that it told about the run in told.json under its user home" \
    grep -q "\"watch-job\": \"$first\"" "$files/told.json"

# A reload with the same block posts nothing: a new name changes the row and leaves the block.
renamed() {
    says rows.0.name "$1"
}
quiet "$jugi" edit watch-job --name "Watch job renamed"
wait_until 10 renamed "Watch job renamed"
sleep 1
check "a reload that shows the same block posts nothing" is_equal \
    "$(field "$state" rows.0.name) $(field "$state" rows.0.block.run) $(field "$state" posted)" "Watch job renamed $first 1"

# Another blocked run of the job tells again, without asking macOS again.
quiet "$jugi" run watch-job
second=$(newest_run)
posted_two() {
    says posted 2
}
wait_until 10 posted_two
check "another blocked run posts one more notification, and macOS asks nothing more" is_equal \
    "$(posted_ids | tr '\n' ' ')$(field "$state" posted.1.title) $(field "$state" permissionAsks)" \
    "watch-job/$first watch-job/$second Watch job renamed 1"

# With the switch off, a blocked run posts nothing, and turning it on posts nothing about that run.
echo "notifications off" >&3
wait_until 10 says notifications false
"$menu" --dump-state >"$work/dump.json" 2>>"$work/output.log"
check "the switch turns off, and --dump-state reads it from the app's file" is_equal \
    "$(field "$work/dump.json" notifications) $(cat "$files/notifications")" "false off"
quiet "$jugi" run watch-job
third=$(newest_run)
wait_until 10 says rows.0.block.run "$third"
sleep 1
check "with the switch off, a blocked run posts nothing" is_equal "$(field "$state" rows.0.block.run) $(field "$state" posted)" "$third 2"
echo "notifications on" >&3
wait_until 10 says notifications true
quiet "$jugi" edit watch-job --name "Watch job"
wait_until 10 renamed "Watch job"
sleep 1
check "turning the switch on posts nothing about the run that blocked while it was off" is_equal \
    "$(field "$state" notifications) $(field "$state" posted) $([ -e "$files/notifications" ] && echo kept || echo deleted)" "true 2 deleted"

# A new app reads what the last one told.
stop_app
start_app
blocked_again() {
    says look attention && says rows.0.block.run "$third" && says notificationPermission notAsked
}
wait_until 30 blocked_again
sleep 1
check "after the app starts again, the run that it already noted posts nothing" is_equal \
    "$(field "$state" rows.0.block.run) $(field "$state" posted) $(field "$state" permissionAsks)" "$third 0 0"
quiet "$jugi" run watch-job
fourth=$(newest_run)
wait_until 10 posted_one
check "the started app posts the next blocked run" is_equal "$(posted_ids)" "watch-job/$fourth"

# Start at login: on registers the app, on again does nothing, and off unregisters it.
echo "login on" >&3
wait_until 10 says openAtLogin enabled
echo "login on" >&3
echo "login off" >&3
wait_until 10 says openAtLogin notRegistered
check "Start at login registers the app once and unregisters it" is_equal \
    "$(field "$state" loginCalls) $(field "$state" loginCalls.0) $(field "$state" loginCalls.1)" "2 register unregister"

# What a click on a notification would do, which the aid finds without clicking.
echo click >&3
clicked() {
    [ -n "$(field "$state" click)" ]
}
wait_until 10 clicked
click=$(field "$state" click)
case $click in
panel) check "a click on a notification would click the menu bar icon, which shows, to open the panel" true ;;
forward) check "a click on a notification would bring jugi forward, because the menu bar does not show its icon" true ;;
*) check "the aid says what a click on a notification would do: '$click'" false ;;
esac

# Automatic runs that stop working tell once, after the notice said so for two minutes. The entry names a jugi that
# is gone, and no launchd has it.
label=$("$jugi" scheduler status --json 2>>"$work/output.log" | plutil -extract label raw -o - - 2>/dev/null)
cat >"$work/user/Library/LaunchAgents/$label.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>$label</string>
    <key>ProgramArguments</key><array><string>$work/gone/jugi</string><string>tick</string></array>
    <key>StandardErrorPath</key><string>$work/home/scheduler/tick.log</string>
</dict>
</plist>
EOF
stopped_posted() {
    posted_ids | grep -qx automatic-runs
}
if ! wait_until 30 says notice.kind broken; then
    check "the notice says that automatic runs are not working within 30 s" false
else
    broken=$(now)
    check "the notice says that automatic runs are not working, and nothing is posted yet" is_equal \
        "$(field "$state" notice.title) $(field "$state" posted)" "Automatic runs are not working 1"
    if ! wait_until 200 stopped_posted; then
        check "automatic runs that stopped working post a notification within 200 s" false
    else
        waited=$(echo "$(now) - $broken" | bc -l | xargs printf '%.0f')
        i=$(($(field "$state" posted) - 1))
        check "automatic runs that stopped working post one notification after the notice said so for $waited s" sh -c \
            '[ "$1" -ge 119 ] && [ "$1" -le 160 ]' - "$waited"
        check "the notification gives the notice's title and its $(field "$state" notice.lines) lines" is_equal \
            "$(field "$state" "posted.$i.title") | $(field "$state" "posted.$i.body")" \
            "Automatic runs are not working | $(each notice.lines)"
        # The app reloads every 30 seconds.
        sleep 31
        check "the next reloads post nothing more" is_equal "$(posted_ids | grep -cx automatic-runs) $(field "$state" posted)" "1 2"
    fi
fi

# When the app cannot keep what it told, it still posts, and the banner says so also after the notification went out.
stop_app
rm -rf "$files"
touch "$files"
start_app
banner_shown() {
    [ "$(field "$state" posted)" = 1 ] && [ -n "$(field "$state" banner)" ]
}
wait_until 30 banner_shown
sleep 1
# The app may name the user home without /private in front.
case $(field "$state" banner) in
"jugi could not note which notifications it posted in "*"/user/Library/Application Support/io.github.dc7303.jugi.menu/told.json"*)
    kept_banner=shown
    ;;
*) kept_banner="'$(field "$state" banner)'" ;;
esac
check "an app that cannot write told.json posts the block it cannot note, and the banner stays and says why" is_equal \
    "$(posted_ids) $kept_banner" "watch-job/$fourth shown"

stop_app
check "no JugiMenu process that the script started is alive" sh -c '! pgrep -f -- "--state-file $1" >/dev/null' - "$state"

[ "$failures" = 0 ] || {
    echo "Output of the commands that the checks ran:"
    cat "$work/output.log" "$work/app.log" 2>/dev/null
    exit 1
}
[ $# -eq 0 ] || echo "Pictures: $renders/menu"
