#!/bin/sh
# Live checks for the terminal app that opens a run's conversation from the menu bar app. The jugi homes and the fake
# user home are new temporary folders, and the app runs with CFFIXED_USER_HOME set to the fake user home, so it keeps the
# chosen terminal app there, and nothing reads or changes ~/.jugi or the person's choice. The only claude on the job's
# PATH is a fake: a run records a session, and when jugi open resumes it, the fake writes where it ran to a marker file
# and exits.
#
# The script never touches the clipboard. The app's state file aid copies the command onto a pasteboard of its own and
# writes what it copied to the state file, which the script runs in sh and zsh. The script reads only the clipboard's
# change count, before and after, which grows each time anything is copied.
#
# The script checks the apps that this Mac offers and chooses each. Unless --no-windows is given, it also opens a
# conversation in Terminal and in iTerm2 when the app offers them,
# which shows their windows; it opens none in another app. Right before it opens anything in an app, it looks for that
# app's process, and it skips the app when the process runs, because closing only its own window there would need a
# macOS permission. Right after the app starts, it notes the process ID, and it quits only that process: Terminal keeps
# its window after the script in it ends, and iTerm2 closes its own. Quitting the process closes every window of it, so
# a window that the person opens in that app while the script keeps it open, such as with its Dock icon, closes too.
# iTerm2 asks "OK to run ...?" before it runs a file that it is asked to open, unless the person told it not to ask
# again, so the script starts iTerm2 with launch arguments that answer OK for that process only and change none of its
# settings.
#
# Usage: menubar-terminal.sh [--no-windows] [renders folder]
set -u

root=$(cd "$(dirname "$0")/../.." && pwd)
windows=yes
if [ "${1:-}" = --no-windows ]; then
    windows=""
    shift
fi
work=$(mktemp -d)
renders_to_remove=""
if [ $# -eq 0 ]; then
    renders=$(mktemp -d)
    renders_to_remove=$renders
else
    renders=$1
fi
failures=0
# The app's temporary folder, where it writes the conversation's script, whatever TMPDIR says.
tmp=$(getconf DARWIN_USER_TEMP_DIR)
app=""
# The terminal apps that the script started, each as <process ID>:<process name>.
started=""
bundle=""
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

cleanup() {
    [ -n "$app" ] && kill "$app" 2>/dev/null
    for entry in $started; do
        is_running "${entry%%:*}" "${entry#*:}" && kill "${entry%%:*}"
    done
    # A script that no terminal app ran is still in the app's temporary folder.
    rm -f "$tmp"/jugi-open-terminal-check-*.command
    [ -n "$bundle" ] && "$lsregister" -u "$bundle" >/dev/null 2>&1
    wait
    chmod -R u+w "$work"
    rm -rf "$work" ${renders_to_remove:+"$renders_to_remove"}
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

pass() {
    echo "PASS $1"
}

fail() {
    echo "FAIL $1"
    failures=$((failures + 1))
}

# Prints nothing when the value is missing or null.
field() {
    plutil -extract "$2" raw -o - "$1" 2>/dev/null
}

# The values of array $2 in JSON file $1, or key $3 of each of its objects, each followed by |.
items() {
    i=0
    while value=$(field "$1" "$2.$i${3:+.$3}") && [ -n "$value" ]; do
        printf '%s|' "$value"
        i=$((i + 1))
    done
}

now() {
    perl -MTime::HiRes=time -e 'printf "%.3f\n", time'
}

wait_until() {
    limit=$1
    shift
    start=$(now)
    until "$@"; do
        [ "$(echo "$(now) - $start > $limit" | bc -l)" = 1 ] && return 1
        sleep 0.1
    done
}

load() {
    sysctl -n vm.loadavg | awk '{ print $2 }'
}

# The clipboard's change count, which grows each time anything is copied. It tells nothing about what was copied.
clipboard_count() {
    osascript -l JavaScript -e 'ObjC.import("AppKit"); $.NSPasteboard.generalPasteboard.changeCount' 2>/dev/null
}

# The bundle identifier of the app that macOS opens .command files with, as LaunchServices answers it.
handler_id() {
    osascript -l JavaScript -e 'ObjC.import("AppKit");
        var app = $.NSWorkspace.sharedWorkspace.URLForApplicationToOpenContentType($.NSClassFromString("UTType").typeWithIdentifier("com.apple.terminal.shell-script"));
        app.isNil() ? "" : $.NSBundle.bundleWithURL(app).bundleIdentifier.js' 2>/dev/null
}

# The process of each terminal app that the script opens a conversation in, and what it sets TERM_PROGRAM to.
process_of() {
    case $1 in Terminal) echo Terminal ;; iTerm2) echo iTerm2 ;; esac
}
term_program_of() {
    case $1 in Terminal) echo Apple_Terminal ;; iTerm2) echo iTerm.app ;; esac
}

# Whether process ID $1 still runs the program named $2, so that a number that macOS gave to another process since is
# left alone.
is_running() {
    [ "$(ps -o comm= -p "$1" 2>/dev/null | sed 's|.*/||')" = "$2" ]
}

# A folder with a space, so that the copied command quotes the jugi next to the app.
if ! built=$(sh "$root/scripts/bundle-app.sh" "$work/Jugi apps" 2>&1); then
    echo "$built"
    echo "scripts/bundle-app.sh failed, so no check ran."
    exit 1
fi
bundle=$built
menu="$bundle/Contents/MacOS/JugiMenu"
jugi="$bundle/Contents/MacOS/jugi"

mkdir -p "$work/bin" "$work/cwd" "$work/user"
cat >"$work/bin/claude" <<'EOF'
#!/bin/sh
if [ "$1" = auth ]; then echo '{"loggedIn": true}'; exit 0; fi
case " $* " in
*" --resume "*)
    printf 'TERM_PROGRAM=%s\nargs=%s\ncwd=%s\nJUGI_HOME=%s\n' "${TERM_PROGRAM:-}" "$*" "$(pwd -P)" "${JUGI_HOME:-}" >"$MARKER.new"
    mv "$MARKER.new" "$MARKER"
    exit 0
    ;;
esac
cat >/dev/null
echo '{"type":"result","is_error":false,"terminal_reason":"completed","result":"done","structured_output":{"outcome":"completed","blocked_reason":"none","blocked_on":"","summary":"Said hello."},"session_id":"s","total_cost_usd":0.01}'
EOF
chmod +x "$work/bin/claude"
cwd=$(cd "$work/cwd" && pwd -P)

# Adds a job to home $1 and runs it once, which records the session s, and prints the run's ID. The job's ID names the
# conversation's scripts, so that the script finds its own among the person's.
add_job() {
    JUGI_HOME="$1" "$jugi" add terminal-check --name "Terminal check" --hourly --cwd "$work/cwd" --prompt "Say hello." \
        --env "PATH=$work/bin:/usr/bin:/bin" --env "MARKER=$work/marker" >>"$work/output.log" 2>&1 &&
        JUGI_HOME="$1" "$jugi" run terminal-check >>"$work/output.log" 2>&1 && ls "$1/runs/terminal-check" | tail -n 1
}
# A home with a space and a quote, so that the copied command quotes it.
home="$work/a home's folder"
if ! run=$(add_job "$home"); then
    cat "$work/output.log"
    echo "The job's first run did not record a session, so no check ran."
    exit 1
fi
choice="$work/user/Library/Application Support/io.github.dc7303.jugi.menu/terminal-app"
# The file that keeps the person's own choice, by its metadata alone: the script reads nothing in it.
real_choice="$HOME/Library/Application Support/io.github.dc7303.jugi.menu/terminal-app"
real_choice_now() {
    stat -f 'inode %i, %z bytes, changed %c' "$real_choice" 2>/dev/null || echo "no file"
}
real_before=$(real_choice_now)

menu_in() {
    JUGI_HOME="$home" CFFIXED_USER_HOME="$work/user" "$menu" "$@"
}

# With nothing chosen, the app that macOS opens .command files with opens conversations when the list offers it, and
# Terminal when it does not, and the list checks its first entry, which names that app.
menu_in --dump-state >"$work/first.json" 2>>"$work/output.log"
offered=$(items "$work/first.json" terminals.offered name)
offered_ids=$(items "$work/first.json" terminals.offered id)
handler=$(handler_id)
default=Terminal
i=0
for id in $(echo "$offered_ids" | tr '|' ' '); do
    [ "$id" = "$handler" ] && default=$(field "$work/first.json" "terminals.offered.$i.name")
    i=$((i + 1))
done
same_as_macos="Same as macOS ($default)"
actions=$(items "$work/first.json" rows.0.actions)
case "|$offered" in
*"|Terminal|"*)
    case "$(field "$work/first.json" terminals.opener)|$(field "$work/first.json" terminals.checked)|$actions" in
    "$default|$same_as_macos|"*"|Open last conversation in $default|Copy command to open last conversation|"*)
        pass "--dump-state offers ${offered%|} on this Mac, whose .command files open in ${handler:-no app}, checks '$same_as_macos' with nothing chosen, and names $default in the row: ${actions%|}"
        ;;
    *) fail "--dump-state opens conversations in '$(field "$work/first.json" terminals.opener)', checks '$(field "$work/first.json" terminals.checked)', and gives the row the actions '$actions', where .command files open in '$handler'" ;;
    esac
    ;;
*) fail "--dump-state offers '$offered', without Terminal" ;;
esac

# A chosen app that the list does not offer, TextEdit, which does not say that it runs scripts, or an app that is gone,
# leaves the default and a notice that names it.
mkdir -p "$(dirname "$choice")"
for kept in "com.apple.TextEdit|TextEdit|which does not say that it runs scripts" "io.example.gone|Gone App|that is gone"; do
    kept_name=$(echo "$kept" | cut -d '|' -f 2)
    printf '%s\n%s\n' "${kept%%|*}" "$kept_name" >"$choice"
    menu_in --dump-state >"$work/gone.json" 2>>"$work/output.log"
    notice="$kept_name is not on this Mac or does not say that it runs scripts, so conversations open in $default."
    if [ "$(field "$work/gone.json" terminals.opener)" = "$default" ] && [ "$(field "$work/gone.json" terminals.notice)" = "$notice" ] &&
        [ "$(field "$work/gone.json" terminals.checked)" = "$same_as_macos" ] && [ "$(items "$work/gone.json" terminals.offered name)" = "$offered" ] &&
        [ "$(items "$work/gone.json" rows.0.actions)" = "$actions" ]; then
        pass "--dump-state with a chosen app ${kept##*|} offers ${offered%|}, opens conversations in $default, checks '$same_as_macos', and says '$notice'"
    else
        fail "--dump-state with a chosen app ${kept##*|} offers '$(items "$work/gone.json" terminals.offered name)', opens conversations in '$(field "$work/gone.json" terminals.opener)', checks '$(field "$work/gone.json" terminals.checked)', and says '$(field "$work/gone.json" terminals.notice)'"
    fi
done

problems=""
menu_in --render "$renders" >>"$work/output.log" 2>&1 || problems="$problems; --render failed"
for picture in panel menu-panel settings menu-terminals menu-row; do
    [ -s "$renders/$picture.png" ] || problems="$problems; $picture.png is missing or empty"
done
if [ -z "$problems" ]; then
    pass "--render draws the panel with the notice, the items of the panel's menu, the Settings window with the notice, the items of its Open conversations in, and the items of the row's menu"
else
    fail "--render:${problems#;}"
fi

state="$work/state.json"
commands="$work/commands"
mkfifo "$commands"
# Starts the app on the home that JUGI_HOME names, or on the default home when the variable is unset, with commands from
# the pipe.
start_app() {
    rm -f "$state"
    CFFIXED_USER_HOME="$work/user" "$menu" --state-file "$state" <"$commands" >>"$work/app.log" 2>&1 &
    app=$!
    exec 3>"$commands"
    wait_until 30 test -s "$state" || fail "the app wrote no state file within 30 s"
}
stop_app() {
    exec 3>&-
    kill "$app"
    wait "$app"
    app=""
}

# Asks the app to open the conversation, as the row's action does.
ask_to_open() {
    rm -f "$work/marker"
    echo "open terminal-check" >&3
    sent=$(now)
}

# Checks that the conversation that the app was asked to open ran in app $1, described by $2.
opened_in() {
    if ! wait_until 60 test -e "$work/marker"; then
        fail "no conversation opened within 60 s of asking for one in $1; the banner says '$(field "$state" banner)'"
        return
    fi
    took=$(echo "$(now) - $sent" | bc -l | xargs printf '%.1f')
    expected="TERM_PROGRAM=$(term_program_of "$1")
args=--resume s
cwd=$cwd
JUGI_HOME=$home"
    if [ "$(cat "$work/marker")" = "$expected" ]; then
        pass "the conversation opened in $1 $took s after asking (load $(load)), $2: claude --resume s in the job's folder and home"
    else
        fail "the conversation opened in $1 $2, but the agent saw: $(tr '\n' ' ' <"$work/marker")"
    fi
}

# The ID of the process named $1 that started since the script last looked, when it appears within 30 s.
started_process() {
    wait_until 30 pgrep -qx "$1" && pgrep -nx "$1"
}

# Opens a conversation in app $1, described by $2, unless the app runs now, and quits the app.
open_and_quit() {
    if [ -z "$windows" ]; then
        echo "SKIP opening a conversation in $1, because of --no-windows"
        return
    fi
    process=$(process_of "$1")
    if [ -z "$process" ]; then
        echo "SKIP opening a conversation in $1, because the script opens them only in Terminal and iTerm2"
        return
    fi
    if pgrep -qx "$process"; then
        echo "SKIP opening a conversation in $1, which is running"
        return
    fi
    how="as it started, $2"
    if [ "$1" = iTerm2 ]; then
        # The arguments go to the defaults of this process only. They answer OK to the question, as a person who told
        # iTerm2 not to ask again would have, and keep iTerm2 from opening a window of its own.
        open -g -b com.googlecode.iterm2 --args -NoSyncConfirmRunOpenFile '<true/>' \
            -NoSyncConfirmRunOpenFile_selection '<integer>0</integer>' -OpenNoWindowsAtStartup '<true/>'
        how="while it ran, $2, started with launch arguments that answer its question"
    else
        ask_to_open
    fi
    if ! pid=$(started_process "$process"); then
        fail "$1 did not start within 30 s"
        return
    fi
    started="$started $pid:$process"
    [ "$1" = iTerm2 ] && ask_to_open
    opened_in "$1" "$how"
    is_running "$pid" "$process" && kill "$pid"
    if wait_until 10 sh -c "! kill -0 $pid 2>/dev/null"; then
        remaining=""
        for entry in $started; do
            [ "$entry" != "$pid:$process" ] && remaining="$remaining $entry"
        done
        started=$remaining
    else
        fail "$1, which the script started as process $pid, did not quit within 10 s"
    fi
}

opener_is() {
    [ "$(field "$state" terminals.opener)" = "$1" ] && [ "$(field "$state" terminals.checked)" = "$2" ] && [ -z "$(field "$state" terminals.notice)" ]
}

# A word in single quotes, as jugi quotes a word with a space.
quote() {
    printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
}

copied_is() {
    [ "$(field "$state" copied)" = "$1" ]
}

# Copies the command as the row's action does, checks it against $1, and runs it in sh and zsh, with the variable $2 when
# it is not empty and no jugi on the PATH; then the agent must see the home $3.
copies() {
    echo "copy terminal-check" >&3
    if ! wait_until 10 copied_is "$1"; then
        fail "the app copied '$(field "$state" copied)', not '$1'"
        return
    fi
    copied=$(field "$state" copied)
    for shell in sh "zsh -f"; do
        rm -f "$work/marker"
        # $shell is split into the shell and its option.
        # shellcheck disable=SC2086
        env -i PATH=/usr/bin:/bin ${2:+"$2"} $shell -c "$copied" >>"$work/output.log" 2>&1
        code=$?
        if [ "$code" = 0 ] && [ "$(sed -n 's/^JUGI_HOME=//p' "$work/marker" 2>/dev/null)" = "$3" ] &&
            [ "$(sed -n 's/^args=//p' "$work/marker")" = "--resume s" ]; then
            pass "the copied $1 ran jugi open in $shell, which resumed the session in the app's home"
        else
            fail "the copied command run in $shell exited $code, and the agent saw: $(tr '\n' ' ' <"$work/marker" 2>/dev/null)"
        fi
    done
}

clipboard_before=$(clipboard_count)
export JUGI_HOME="$home"
start_app
if [ "$(field "$state" terminals.notice)" = "$notice" ]; then
    open_and_quit "$default" "the default while the chosen app is gone"
else
    fail "the running app says '$(field "$state" terminals.notice)' about the chosen app that is gone"
fi

# Each entry of the list chooses its app. Names may hold spaces, and bundle identifiers do not.
i=0
for id in $(echo "$offered_ids" | tr '|' ' '); do
    name=$(field "$work/first.json" "terminals.offered.$i.name")
    i=$((i + 1))
    echo "terminal $id" >&3
    if wait_until 10 opener_is "$name" "$name"; then
        case $(items "$state" rows.0.actions) in
        *"|Open last conversation in $name|"*)
            pass "choosing $name ($id) makes it open conversations, checks it in the list, drops the notice, and names it in the row"
            [ "$name" != "$default" ] && open_and_quit "$name" "the chosen app"
            ;;
        *) fail "after choosing $name the row's actions are '$(items "$state" rows.0.actions)'" ;;
        esac
    else
        fail "after choosing $name ($id) the app opens conversations in '$(field "$state" terminals.opener)' and checks '$(field "$state" terminals.checked)'"
    fi
done

copies "JUGI_HOME=$(quote "$home") $(quote "$jugi") open terminal-check $run" "" "$home"
stop_app

# The choice lasts: a new process of the app reads the last app that the loop chose, $name ($id).
menu_in --dump-state >"$work/after.json" 2>>"$work/output.log"
kept=$(tr '\n' '|' <"$choice")
if [ "$(field "$work/after.json" terminals.opener)" = "$name" ] && [ "$kept" = "$id|$name|" ]; then
    pass "after the app quit, --dump-state still opens conversations in $name, which the fake user home's file keeps as $kept"
else
    fail "after the app quit, --dump-state opens conversations in '$(field "$work/after.json" terminals.opener)', where $name was chosen last, and the file holds '$kept'"
fi

banner_starts() {
    case $(field "$state" banner) in "$1"*) return 0 ;; esac
    return 1
}

# On the default home, the copied command names no home. Before it, a chosen app that is gone and its notice, which
# Same as macOS forgets, as Dismiss on the notice does: first from a folder that the app cannot change, then for real.
unset JUGI_HOME
echo io.example.gone >"$choice"
if default_run=$(add_job "$work/user/.jugi"); then
    start_app
    chmod u-w "$(dirname "$choice")"
    echo "terminal macos" >&3
    if wait_until 10 banner_starts "jugi could not forget the terminal app you chose: " && [ -e "$choice" ]; then
        pass "when the choice cannot be deleted, choosing '$same_as_macos' keeps it, and the banner says '$(field "$state" banner)'"
    else
        fail "when the choice cannot be deleted, the banner says '$(field "$state" banner)', and the choice file holds '$(cat "$choice" 2>/dev/null)'"
    fi
    chmod u+w "$(dirname "$choice")"
    echo "terminal macos" >&3
    if wait_until 10 opener_is "$default" "$same_as_macos" && [ ! -e "$choice" ] && [ -z "$(field "$state" banner)" ]; then
        pass "choosing '$same_as_macos' again deletes the choice, drops the notice and the banner, and opens conversations in $default"
    else
        fail "after choosing '$same_as_macos' again the app opens conversations in '$(field "$state" terminals.opener)', checks '$(field "$state" terminals.checked)', says '$(field "$state" terminals.notice)', and shows the banner '$(field "$state" banner)', and the choice file holds '$(cat "$choice" 2>/dev/null)'"
    fi
    copies "$(quote "$jugi") open terminal-check $default_run" "CFFIXED_USER_HOME=$work/user" ""
    stop_app
else
    fail "the job's first run in the default home did not record a session"
fi
clipboard_after=$(clipboard_count)

if [ -n "$clipboard_before" ] && [ "$clipboard_after" = "$clipboard_before" ]; then
    pass "nothing was copied to the clipboard while the app ran: its change count stayed $clipboard_before"
else
    fail "the clipboard's change count went from '$clipboard_before' to '$clipboard_after' while the app ran; if nobody copied anything then, the app wrote to it"
fi
real_after=$(real_choice_now)
if [ "$real_after" = "$real_before" ]; then
    pass "the file that keeps the person's own choice of terminal app is as it was ($real_after)"
else
    fail "the file that keeps the person's own choice of terminal app changed from '$real_before' to '$real_after'"
fi

renders_to_remove=""
echo "Renders:"
for picture in panel menu-panel settings menu-terminals menu-row; do
    echo "  $renders/$picture.png"
done
[ "$failures" -eq 0 ]
