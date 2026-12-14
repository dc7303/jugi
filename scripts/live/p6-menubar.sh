#!/bin/sh
# Live checks for P6, the menu bar app. Every jugi home and fake user home is a new temporary folder, and every app
# runs with CFFIXED_USER_HOME set to its fake user home, so nothing reads or changes ~/.jugi or the real
# ~/Library/LaunchAgents. No job can start an agent: the only claude on the jobs' PATH is a fake that answers the
# login check and refuses anything else, and every job that runs has a precheck that fails or a fake claude that says
# it is not logged in. The schedulers are real: jugi scheduler on loads each into launchd with a fake tick as its
# program, which writes the heartbeat and starts no job, and the script turns each off again when it ends. Only the
# app's own Repair loads a real jugi tick, for a home whose jobs cannot start an agent, and the app turns it off again.
set -u

root=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d)
renders_to_remove=""
if [ $# -eq 0 ]; then
    renders=$(mktemp -d)
    renders_to_remove=$renders
else
    renders=$1
fi
failures=0
app=""
slow_run=""
idler=""
holder=""
bundle=""
schedulers=""
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

cleanup() {
    [ -n "$slow_run" ] && kill "$slow_run" 2>/dev/null
    [ -n "$app" ] && kill "$app" 2>/dev/null
    [ -n "$idler" ] && kill "$idler" 2>/dev/null
    [ -n "$holder" ] && kill "$holder" 2>/dev/null
    for fixture in fresh napping; do
        pid=$(launched "$fixture") && kill $pid 2>/dev/null
    done
    [ -n "$bundle" ] && "$lsregister" -u "$bundle" >/dev/null 2>&1
    wait
    chmod -R u+rwx "$work" 2>/dev/null
    for fixture in $schedulers; do
        label=$(label_in "$fixture")
        scheduler_in "$fixture" off >>"$work/output.log" 2>&1 || launchctl bootout "gui/$(id -u)/$label" 2>/dev/null
        launchctl print "gui/$(id -u)/$label" >/dev/null 2>&1 && echo "FAIL launchd still has $label of $fixture loaded"
    done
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

quiet() {
    "$@" >>"$work/output.log" 2>&1
}

# Prints nothing when the value is missing or null.
field() {
    plutil -extract "$2" raw -o - "$1" 2>/dev/null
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

# jugi scheduler with the home and the user home of fixture $1.
scheduler_in() {
    fixture=$1
    shift
    JUGI_HOME="$work/$fixture/home" CFFIXED_USER_HOME="$work/$fixture/user" "$jugi" scheduler "$@"
}

# The launchd label of fixture $1, as jugi derives it.
label_in() {
    scheduler_in "$1" status --json 2>/dev/null | plutil -extract label raw -o - - 2>/dev/null
}

# Turns on the scheduler of fixture $1 as a person does, with program $2 or the fake tick, and records its label.
scheduler_on() {
    case " $schedulers " in *" $1 "*) ;; *) schedulers="$schedulers $1" ;; esac
    if scheduler_in "$1" on --program "${2:-$tick}" >>"$work/output.log" 2>&1; then
        echo "$(label_in "$1") $1" >>"$work/labels"
    else
        fail "jugi scheduler on for $1: $(tail -n 1 "$work/output.log")"
    fi
}

# Whether jugi scheduler status of fixture $1 says $2 about launchd.
launchd_says() {
    scheduler_in "$1" status 2>/dev/null | grep '^launchd ' | grep -qF -- "$2"
}

# Has launchd start the tick of fixture $1 now, and waits until status says $2 about how it ended.
tick_now() {
    launchctl kickstart -k "gui/$(id -u)/$(label_in "$1")" >>"$work/output.log" 2>&1
    wait_until 10 launchd_says "$1" "$2" || fail "launchd did not say '$2' about the tick of $1 within 10 s"
}

# A process started in the background through one of these would be a subshell, so the background ones are started
# directly.
jugi_in() {
    fixture=$1
    shift
    JUGI_HOME="$work/$fixture/home" "$jugi" "$@"
}

menu_in() {
    fixture=$1
    shift
    JUGI_HOME="$work/$fixture/home" CFFIXED_USER_HOME="$work/$fixture/user" "$menu" "$@"
}

add() {
    fixture=$1
    id=$2
    name=$3
    shift 3
    quiet jugi_in "$fixture" add "$id" --name "$name" --cwd "$work/cwd" --env "PATH=$work/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
        --prompt "Summarize what changed yesterday." "$@"
}

runs_of() {
    ls "$work/$1/home/runs/$2" 2>/dev/null
}

newest_run() {
    runs_of "$1" "$2" | tail -n 1
}

# The pid of the app that LaunchServices started on the home of fixture $1, which is not a child of this script.
launched() {
    pgrep -f -- "--state-file $work/$1/state.json"
}

look_in() {
    [ "$(field "$work/$1/state.json" look)" = "$2" ]
}

new_run_ended() {
    [ "$(runs_of "$1" "$2" | wc -l)" -gt "$3" ] && [ -n "$(field "$work/$1/home/runs/$2/$(newest_run "$1" "$2")/run.json" outcome.kind)" ]
}

if ! quiet swift build --package-path "$root" -c release; then
    cat "$work/output.log"
    echo "The release build failed, so no check ran."
    exit 1
fi
bin=$(swift build --package-path "$root" -c release --show-bin-path)
jugi="$bin/jugi"
menu="$bin/JugiMenu"

mkdir -p "$work/bin" "$work/cwd"
cat >"$work/bin/claude" <<'EOF'
#!/bin/sh
if [ "$*" = "auth status --json" ]; then
    echo '{"loggedIn": true}'
    exit 0
fi
echo "This fake claude only answers auth status --json." >&2
exit 1
EOF
chmod +x "$work/bin/claude"

# Stands in for jugi tick in the entries that jugi scheduler on writes, so that launchd starts no job: it writes the
# heartbeat with the entry's id, as jugi tick does. The word in the home's fake-tick file changes that: hold writes no
# heartbeat, and exit <code> or term ends the tick that way after it writes one.
tick="$work/bin/tick"
cat >"$tick" <<'EOF'
#!/bin/sh
[ "$1" = tick ] || exit 64
mode=$(cat "$JUGI_HOME/fake-tick" 2>/dev/null)
[ "$mode" = hold ] && exit 0
printf '%s\n%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$JUGI_ENTRY_ID" >"$JUGI_HOME/scheduler/heartbeat.new" &&
    mv "$JUGI_HOME/scheduler/heartbeat.new" "$JUGI_HOME/scheduler/heartbeat" || exit 1
case $mode in
"exit "*) exit "${mode#exit }" ;;
term) kill -TERM $$ ;;
esac
exit 0
EOF
chmod +x "$tick"

explanation="gh: You are not logged into any GitHub hosts. To log in, run: gh auth login. The job reads the open pull requests of the repository and posts a summary as a comment, so it cannot do anything until the login works again."
blocking="echo '$explanation'; exit 1"

add idle daily-report "Daily report" --daily 09:00
# In the idle home the precheck waits 3 s first, so the app has time to show the row running.
add idle gh-check "GitHub check" --weekdays 08:30 --precheck "sleep 3; $blocking"
add idle priority "Priority probe" --hourly --precheck 'ps -o pri= -p $$; exit 1'
add running slow "Slow precheck" --hourly --precheck 'sleep 110; exit 1'
add running daily-report "Daily report" --daily 09:00
add attention gh-check "GitHub check" --weekdays 08:30 --precheck "$blocking"
add attention daily-report "Daily report" --daily 09:00
add broken daily-report "Daily report" --daily 09:00
for fixture in idle running attention; do
    scheduler_on "$fixture"
done
# The broken fixture's entry runs a program that is gone, so launchd cannot start the tick.
cp "$tick" "$work/broken/jugi"
scheduler_on broken "$work/broken/jugi"
rm "$work/broken/jugi"
tick_now broken "exit code 78"
quiet jugi_in attention run gh-check
JUGI_HOME="$work/running/home" "$jugi" run slow >/dev/null 2>&1 &
slow_run=$!

problems=""
expect() {
    actual=$(field "$work/$1.json" "$2")
    [ "$actual" = "$3" ] || problems="$problems; $1 $2 is '$actual', not '$3'"
}
running_shows() {
    menu_in running --dump-state >"$work/running.json" 2>>"$work/output.log" && [ "$(field "$work/running.json" look)" = running ]
}
wait_until 30 running_shows
for fixture in idle attention broken; do
    menu_in "$fixture" --dump-state >"$work/$fixture.json" 2>>"$work/output.log" || problems="$problems; --dump-state failed for $fixture"
done
expect idle look normal
expect idle notice.kind ""
expect idle rows 3
for i in 0 1 2; do expect idle "rows.$i.mark" idle; done
expect running look running
expect running notice.kind ""
expect running rows.0.id slow
expect running rows.0.mark running
expect attention look attention
expect attention notice.kind ""
expect attention rows.0.id gh-check
expect attention rows.0.mark attention
expect attention rows.0.block.headline "Precheck failed"
expect attention rows.0.block.explanation "$explanation"
expect attention rows.0.block.command "$blocking"
expect attention rows.0.block.run "$(newest_run attention gh-check)"
expect broken look attention
expect broken notice.kind broken
expect broken notice.lines.0 "The jugi program that automatic runs start is missing: $work/broken/jugi"
expect broken notice.lines.1 "macOS could not start the last check that starts jobs on time."
expect broken notice.lines 2
expect broken notice.fix ""
expect broken notice.actionTitle Repair
if [ -z "$problems" ]; then
    pass "--dump-state gives the expected snapshot for idle jobs, a running job, a blocked job, and a broken scheduler"
else
    fail "--dump-state:${problems#;}"
fi

# The pictures --render draws for a home: the icon, the panel, the panel while jugi scheduler runs, the items of the
# panel's menu, the new form refused for an ID it cannot make from the name, a blank name, and a cron expression, the
# forms that need a job (the edit form, the new form with a taken ID, the edit form refused for a blank name and a time
# limit of 0, and the edit form of values it keeps), and, where a row is blocked, that row closed and open.
pictures() {
    echo icon panel panel-scheduler menu-panel form-new form-new-id form-new-name form-new-schedule
    echo form-edit form-new-taken form-edit-name form-edit-limit form-edit-kept
    # The new form of a command job, with Advanced open.
    echo form-new-command
    # The three looks of the icon on a light and a dark menu bar, at twice and at their real size.
    echo icon-looks icon-looks-1x
    # The Settings window, also while macOS does not allow notifications, while it waits to start jugi at login, in an
    # app without notifications or login items, and after macOS refused to start jugi at login.
    echo settings settings-notifications-refused settings-login-needs-approval settings-greyed-out settings-login-failed
    if [ "$1" = attention ]; then echo row-block row-block-open; fi
}
problems=""
for fixture in idle running attention broken; do
    quiet menu_in "$fixture" --render "$renders/$fixture" || problems="$problems; --render failed for $fixture"
    for picture in $(pictures "$fixture"); do
        [ -s "$renders/$fixture/$picture.png" ] || problems="$problems; $fixture/$picture.png is missing or empty"
    done
done
if [ -z "$problems" ]; then
    pass "--render writes the icon, the panel, the panel while jugi scheduler runs, the items of the panel's menu, the Settings window in each state, the forms with each of their messages, and the blocked row closed and open"
else
    fail "--render:${problems#;}"
fi
kill "$slow_run"
wait "$slow_run"
slow_run=""

# The row of a job blocked with a fix, and of one whose precheck colours its words, rings the bell, and turns its text
# around, says what jugi show and jugi list say: the fix whole beside the explanation, and each line once and plain. The
# fake claude of the first job says that it is not logged in, so the run stops before an agent starts.
row_in() {
    i=0
    while id=$(field "$1" "rows.$i.id") && [ -n "$id" ]; do
        [ "$id" = "$2" ] && echo "$i" && return 0
        i=$((i + 1))
    done
    return 1
}
mkdir -p "$work/logged-out"
sed 's/"loggedIn": true/"loggedIn": false/' "$work/bin/claude" >"$work/logged-out/claude"
chmod +x "$work/logged-out/claude"
coloured='printf "\033[1mgithub.com\033[0m\n  \033[31mX\033[0m Failed to log in\007\n  - Run \342\200\256gh auth login\n"; exit 1'
quiet jugi_in blocks add login-check --name "Login check" --daily 09:00 --cwd "$work/cwd" \
    --env "PATH=$work/logged-out:/usr/bin:/bin:/usr/sbin:/sbin" --prompt "Summarize what changed yesterday."
add blocks coloured "Coloured precheck" --daily 09:00 --precheck "$coloured"
quiet jugi_in blocks run login-check
quiet jugi_in blocks run coloured
problems=""
menu_in blocks --dump-state >"$work/blocks.json" 2>>"$work/output.log" || problems="$problems; --dump-state failed for blocks"
jugi_in blocks list >"$work/list.txt" 2>&1
jugi_in blocks show login-check >"$work/show-login.txt" 2>&1
jugi_in blocks show coloured >"$work/show-coloured.txt" 2>&1
login=$(row_in "$work/blocks.json" login-check) || problems="$problems; the app has no row for login-check"
said=$(sed -n 's/^Needs attention: run [^ ]* was blocked on \(.*\) (authentication): \(.*\)$/\1|\2/p' "$work/show-login.txt")
on=${said%%|*}
explanation_shown=$(field "$work/blocks.json" "rows.$login.block.explanation")
fix_shown=$(field "$work/blocks.json" "rows.$login.block.fix")
[ -n "$on" ] || problems="$problems; jugi show login-check does not say a login blocked it: $(sed -n 2p "$work/show-login.txt")"
[ "${said#*|}" = "$explanation_shown $fix_shown Then run jugi run login-check." ] ||
    problems="$problems; jugi show says '${said#*|}', and the row says '$explanation_shown' with the fix '$fix_shown'"
[ "$(field "$work/blocks.json" "rows.$login.block.headline")" = "$on: login needed" ] ||
    problems="$problems; the row's headline is '$(field "$work/blocks.json" "rows.$login.block.headline")' for a login of $on"
grep -q "^login-check .*blocked on $on (authentication)" "$work/list.txt" || problems="$problems; jugi list does not say login-check was blocked on $on"
coloured_row=$(row_in "$work/blocks.json" coloured) || problems="$problems; the app has no row for coloured"
shown=$(field "$work/blocks.json" "rows.$coloured_row.block.explanation")
detail=$(sed -n 's/^Needs attention: run [^ ]* was blocked on .* (precheck): \(.*\)\. Fix that, then run jugi run coloured\.$/\1/p' "$work/show-coloured.txt")
for control in "$(printf '\033')" "$(printf '\007')" "$(printf '\342\200\256')"; do
    case $shown in *"$control"*) problems="$problems; the row of coloured holds a control character: $shown" ;; esac
done
[ -n "$detail" ] && [ "$(printf '%s\n' "$shown" | tail -n 1 | sed 's/^ *//')" = "$detail" ] ||
    problems="$problems; the last line of the row of coloured is '$(printf '%s\n' "$shown" | tail -n 1)', and jugi show says '$detail'"
[ "$(printf '%s\n' "$shown" | grep -cF -- "$detail")" = 1 ] || problems="$problems; the row of coloured shows '$detail' more than once: $shown"
# jugi list cuts the precheck's command, which is the name of the block, before "(precheck)".
grep -q "^coloured  *needs attention .* blocked on " "$work/list.txt" &&
    [ "$(field "$work/blocks.json" "rows.$coloured_row.mark")" = attention ] &&
    [ "$(field "$work/blocks.json" "rows.$coloured_row.block.headline")" = "Precheck failed" ] ||
    problems="$problems; jugi list says '$(grep '^coloured ' "$work/list.txt")', and the row of coloured is marked $(field "$work/blocks.json" "rows.$coloured_row.mark") with the headline '$(field "$work/blocks.json" "rows.$coloured_row.block.headline")'"
if [ -z "$problems" ]; then
    pass "a row says what jugi show and jugi list say: '$on: login needed' with the fix '$fix_shown', and 'Precheck failed' with the precheck's last line '$detail' once and plain"
else
    fail "rows against jugi show and jugi list:${problems#;}"
fi

# The app says what jugi scheduler status says: the same word for the scheduler, a notice of the matching kind with the
# icon to go with it, Repair only where jugi scheduler on is a fix, and the other fixes in the words of status, with no
# words of the launch file's format. Each case changes a scheduler that works, and turning it on again restores it.
add sched daily-report "Daily report" --daily 09:00
scheduler_on sched
sched_home="$work/sched/home"
plist="$work/sched/user/Library/LaunchAgents/$(label_in sched).plist"

# Away from the start of a minute, when launchd starts a tick, which could change what it says between the two reads.
mid_minute() {
    second=$(date +%S)
    [ "${second#0}" -ge 3 ] && [ "${second#0}" -le 50 ]
}

# Case $1: status says that the scheduler is $2, and a line of the app's notice holds $3.
same_words() {
    wait_until 60 mid_minute
    scheduler_in sched status >"$work/status.txt" 2>&1
    menu_in sched --dump-state >"$work/sched.json" 2>>"$work/output.log"
    word=$(sed -n 's/^Scheduler  *//p' "$work/status.txt")
    fixes=$(sed -n 's/.*Fix: //p' "$work/status.txt")
    others=$(printf '%s' "$fixes" | perl -pe 's/Run jugi scheduler on[^.]*\.\s*//g; s/\s+$//')
    kind=$(field "$work/sched.json" notice.kind)
    look=$(field "$work/sched.json" look)
    action=$(field "$work/sched.json" notice.actionTitle)
    notice_fix=$(field "$work/sched.json" notice.fix)
    lines=$(i=0; while line=$(field "$work/sched.json" "notice.lines.$i") && [ -n "$line" ]; do echo "$line"; i=$((i + 1)); done)
    wrong=""
    [ "$word" = "$2" ] || wrong="$wrong; status says '$word', not '$2'"
    case $word in
    on) expected_kind="" expected_look=normal ;;
    off) expected_kind=off expected_look=attention ;;
    *) expected_kind=broken expected_look=attention ;;
    esac
    [ "$kind" = "$expected_kind" ] && [ "$look" = "$expected_look" ] ||
        wrong="$wrong; the app shows the notice '$kind' and the $look look for a scheduler that status calls $word"
    [ "$notice_fix" = "$others" ] || wrong="$wrong; the notice says '$notice_fix', and status says 'Fix: $fixes'"
    if [ "$fixes" != "$others" ]; then
        [ -n "$action" ] || wrong="$wrong; the notice has no action, and status says 'Fix: $fixes'"
    else
        [ -z "$action" ] || wrong="$wrong; the notice offers $action, and status says 'Fix: $fixes'"
    fi
    [ -z "${3:-}" ] || printf '%s\n' "$lines" | grep -qF -- "$3" || wrong="$wrong; no line of the notice holds '$3': $lines"
    ! printf '%s\n' "$lines" | grep -qE 'ProgramArguments|EnvironmentVariables|StandardErrorPath|property list|plist' ||
        wrong="$wrong; a line of the notice names the launch file's format: $lines"
    if [ -z "$wrong" ]; then
        pass "for $1, status says $word${fixes:+ with 'Fix: $fixes'}, and the app shows ${kind:-no notice}${action:+ with $action}${notice_fix:+ and '$notice_fix'}"
    else
        fail "for $1:${wrong#;}"
    fi
}

restore() {
    rm -f "$sched_home/fake-tick"
    chmod 700 "$sched_home/scheduler" "$sched_home/jobs"
    scheduler_on sched
}

same_words "a scheduler that works" on
quiet scheduler_in sched off
same_words "a scheduler that is off" off
restore
quiet launchctl bootout "gui/$(id -u)/$(label_in sched)"
same_words "an entry that launchd does not have" "not working" "macOS has not loaded the launch file that starts automatic runs."
restore
rm "$plist"
same_words "an entry that launchd has without its file" "not working" "macOS has automatic runs loaded, but their launch file is gone."
restore
echo "not a property list" >"$plist"
same_words "an entry file that cannot be read" "not working" "The launch file that starts automatic runs cannot be read."
restore
cp "$tick" "$work/sched/jugi"
scheduler_on sched "$work/sched/jugi"
rm "$work/sched/jugi"
tick_now sched "exit code 78"
same_words "a program that is gone" "not working" "The jugi program that automatic runs start is missing: $work/sched/jugi"
restore
echo hold >"$sched_home/fake-tick"
rm "$sched_home/scheduler/heartbeat"
same_words "no heartbeat" "not working" "The check that starts jobs on time has not run yet."
date -u -v-10M +%Y-%m-%dT%H:%M:%SZ >"$sched_home/scheduler/heartbeat"
same_words "a heartbeat 10 minutes old" "not working" "The check that starts jobs on time last ran "
date -u -v+10M +%Y-%m-%dT%H:%M:%SZ >"$sched_home/scheduler/heartbeat"
same_words "a heartbeat 10 minutes ahead of the clock" "not working" "The last check that starts jobs on time is dated "
restore
chmod 500 "$sched_home/scheduler"
same_words "a scheduler folder that cannot be written" "not working" "The check that starts jobs on time cannot write to "
restore
chmod 000 "$sched_home/jobs"
same_words "a jobs folder that cannot be read" "not working" "The check that starts jobs on time cannot read the jobs in "
restore
echo "exit 2" >"$sched_home/fake-tick"
tick_now sched "exited with 2"
same_words "a tick that found the disk full" "not working" "The last check that starts jobs on time stopped because the disk is full."
quiet menu_in sched --render "$renders/sched" || fail "--render failed for sched while its tick found the disk full"
echo "exit 1" >"$sched_home/fake-tick"
tick_now sched "exited with 1"
same_words "a tick that failed" "not working" "The last check that starts jobs on time ended with exit code 1."
echo term >"$sched_home/fake-tick"
tick_now sched "signal 15"
same_words "a tick that a signal ended" "not working" "Signal 15 (Terminated) ended the last check that starts jobs on time."
restore

state="$work/state.json"
look_is() {
    [ "$(field "$state" look)" = "$1" ]
}
mkfifo "$work/commands"
JUGI_HOME="$work/idle/home" CFFIXED_USER_HOME="$work/idle/user" "$menu" --state-file "$state" <"$work/commands" >>"$work/app.log" 2>&1 &
app=$!
exec 3>"$work/commands"
if ! wait_until 30 look_is normal; then
    fail "the app did not write the normal look to its state file within 30 s"
else
    jugi_in idle run gh-check >>"$work/output.log" 2>&1
    code=$?
    blocked=$(now)
    if [ "$code" != 2 ]; then
        fail "jugi run gh-check exited with $code, not 2 for blocked"
    elif wait_until 10 look_is attention; then
        pass "the state file showed the attention look $(echo "$(now) - $blocked" | bc -l | xargs printf '%.2f') s after the run ended blocked"
    else
        fail "the state file did not show the attention look within 10 s of the run ending blocked"
    fi
fi

# Run again, through the app's standard input: the row runs, and then shows the block of the new run.
row_of() {
    i=0
    while id=$(field "$state" "rows.$i.id") && [ -n "$id" ]; do
        [ "$id" = "$1" ] && echo "$i" && return 0
        i=$((i + 1))
    done
    return 1
}
row_field() {
    i=$(row_of "$1") && field "$state" "rows.$i.$2"
}
row_runs() {
    [ "$(row_field gh-check mark)" = running ]
}
row_shows_new_block() {
    newest=$(newest_run idle gh-check)
    [ "$newest" != "$blocked_run" ] && [ "$(row_field gh-check mark)" = attention ] && [ "$(row_field gh-check block.run)" = "$newest" ]
}
blocked_run=$(newest_run idle gh-check)
echo "run gh-check" >&3
if ! wait_until 30 row_runs; then
    fail "after Run again the state file did not show the row of gh-check running within 30 s"
elif ! wait_until 30 row_shows_new_block; then
    fail "after Run again the row of gh-check ran but then showed mark '$(row_field gh-check mark)' and the block of run '$(row_field gh-check block.run)', not the block of its new run"
elif [ "$(row_field gh-check block.headline)" != "Precheck failed" ] || [ "$(row_field gh-check block.explanation)" != "$explanation" ]; then
    fail "after Run again the row of gh-check showed the headline '$(row_field gh-check block.headline)' and the text '$(row_field gh-check block.explanation)'"
else
    pass "after Run again the row of gh-check ran, then showed the block of its new run $(newest_run idle gh-check), which ended $(field "$work/idle/home/runs/gh-check/$(newest_run idle gh-check)/run.json" outcome.kind)"
fi

# A run the app started is not confined to the efficiency cores.
echo "run priority" >&3
if wait_until 60 new_run_ended idle priority 0; then
    priority=$(tr -d ' \n' <"$work/idle/home/runs/priority/$(newest_run idle priority)/precheck.log")
    own=$(ps -o pri=,nice= -p "$app" | xargs printf 'priority %s, nice %s')
    if [ -n "$priority" ] && [ "$priority" != 4 ]; then
        pass "the precheck of a run the app started had priority $priority (the app itself: $own)"
    else
        fail "the precheck of a run the app started had priority '$priority' (the app itself: $own)"
    fi
else
    fail "run priority on the app's standard input made no run record within 60 s"
fi

# The buttons of the notice and the menu, sent through the app's standard input, run the real jugi scheduler on and
# off. While another on or off holds the lock, the panel says that it waits, and when the wait runs out it gives
# jugi's own words. Then on loads the jugi next to the app, and off unloads it.
idle_label=$(label_in idle)
idle_entry="$work/idle/user/Library/LaunchAgents/$idle_label.plist"
idle_word() {
    scheduler_in idle status 2>/dev/null | sed -n 's/^Scheduler  *//p'
}
progress_says() {
    case $(field "$state" progress) in "$1"*) return 0 ;; esac
    return 1
}
banner_shown() {
    [ -n "$(field "$state" banner)" ] && [ -z "$(field "$state" progress)" ]
}
perl -MFcntl=:flock -e 'open(my $f, ">>", shift) or die "$!\n"; flock($f, LOCK_EX) or die "$!\n"; $| = 1; print "held\n"; sleep 60' \
    "$work/idle/home/scheduler/.lock" >"$work/held.txt" 2>&1 &
holder=$!
wait_until 5 grep -q held "$work/held.txt"
echo "scheduler on" >&3
sent=$(now)
if ! wait_until 5 progress_says "Turning on automatic runs."; then
    fail "while another on or off held the lock, the panel did not say that it was turning on automatic runs within 5 s"
elif ! wait_until 60 banner_shown; then
    fail "the panel still said '$(field "$state" progress)' 60 s after another on or off took the lock"
else
    waited=$(echo "$(now) - $sent" | bc -l | xargs printf '%.1f')
    banner=$(field "$state" banner)
    case $banner in
    "Another jugi scheduler on or off for this home held "*"Run it again when that one has ended.")
        if [ "$(echo "$waited >= 40" | bc -l)" = 1 ] && [ "$(idle_word)" = on ] && launchctl print "gui/$(id -u)/$idle_label" >/dev/null 2>&1; then
            pass "while another on or off held the lock, the panel said that it was turning on automatic runs for $waited s, then '$banner'"
        else
            fail "the panel gave up after $waited s, and status says '$(idle_word)' with $idle_label $(launchctl print "gui/$(id -u)/$idle_label" >/dev/null 2>&1 || echo not) loaded"
        fi
        ;;
    *) fail "after another on or off held the lock, the banner says '$banner'" ;;
    esac
fi
kill "$holder"
wait "$holder"
holder=""

# On, now that the lock is free: the entry runs the jugi next to the app, and the banner of the failed on goes away.
before_id=$(plutil -extract EnvironmentVariables.JUGI_ENTRY_ID raw -o - "$idle_entry" 2>/dev/null)
turned_on() {
    [ -z "$(field "$state" progress)" ] && [ "$(idle_word)" = on ] &&
        [ "$(plutil -extract EnvironmentVariables.JUGI_ENTRY_ID raw -o - "$idle_entry" 2>/dev/null)" != "$before_id" ]
}
echo "scheduler on" >&3
if ! wait_until 30 turned_on; then
    fail "after Repair, status says '$(idle_word)' and the panel says '$(field "$state" progress)' after 30 s"
else
    program=$(plutil -extract ProgramArguments.0 raw -o - "$idle_entry" 2>/dev/null)
    entry_id=$(plutil -extract EnvironmentVariables.JUGI_ENTRY_ID raw -o - "$idle_entry" 2>/dev/null)
    if [ "$program" -ef "$jugi" ] && [ "$entry_id" != "$before_id" ] && [ -z "$(field "$state" banner)" ] && [ -z "$(field "$state" notice.kind)" ]; then
        pass "after Repair, status says on, launchd runs $program tick for the new entry, and the panel shows no banner and no notice"
    else
        fail "after Repair, the entry runs '$program' with id '$entry_id' (before: '$before_id'), the banner says '$(field "$state" banner)', and the notice is '$(field "$state" notice.kind)'"
    fi
fi

# Off: launchd unloads the label and the entry file goes, and the notice says that automatic runs are off.
turned_off() {
    [ "$(field "$state" notice.kind)" = off ] && [ -z "$(field "$state" progress)" ]
}
echo "scheduler off" >&3
if ! wait_until 30 turned_off; then
    fail "after Turn off automatic runs, the notice is '$(field "$state" notice.kind)' after 30 s"
elif [ "$(idle_word)" = off ] && ! launchctl print "gui/$(id -u)/$idle_label" >/dev/null 2>&1 && [ ! -e "$idle_entry" ] &&
    [ "$(field "$state" notice.actionTitle)" = "Turn on" ]; then
    pass "after Turn off automatic runs, status says off, launchd has no $idle_label, its file is gone, and the notice offers Turn on"
else
    fail "after Turn off automatic runs, status says '$(idle_word)', the file $([ -e "$idle_entry" ] || echo "does not ")exists, and the notice offers '$(field "$state" notice.actionTitle)'"
fi

exec 3>&-
kill "$app"
wait "$app"
if kill -0 "$app" 2>/dev/null || pgrep -f -- "--state-file $state" >/dev/null; then
    fail "the JugiMenu process $app that the script started is still alive"
else
    pass "no JugiMenu process that the script started is alive"
fi
app=""

"$menu" --flag >/dev/null 2>"$work/usage.txt"
code=$?
if [ "$code" = 64 ] && [ "$(head -n 1 "$work/usage.txt")" = "usage: JugiMenu" ]; then
    pass "an unknown --flag printed the usage and exited 64"
else
    fail "an unknown --flag exited with $code and printed '$(head -n 1 "$work/usage.txt")'"
fi

languages="$work/languages.json"
JUGI_HOME="$work/idle/home" CFFIXED_USER_HOME="$work/idle/user" "$menu" --state-file "$languages" -AppleLanguages "(en)" \
    </dev/null >>"$work/app.log" 2>&1 &
app=$!
if wait_until 30 test -s "$languages"; then
    pass "the app started with -AppleLanguages \"(en)\" after its own arguments and wrote its state file"
else
    fail "the app given -AppleLanguages \"(en)\" after its own arguments wrote no state file within 30 s"
fi
kill "$app" 2>/dev/null
wait "$app"
kill -0 "$app" 2>/dev/null && fail "the JugiMenu process $app that the script started is still alive"
app=""

# Started through LaunchServices as opening it in the Finder does, but without coming to the front, the app shows a
# block about as soon after it has sat idle long enough for App Nap as just after it started. Meanwhile launchd runs the
# fake tick every minute, so that the look stays normal. macOS runs a napping app at priority 4; an app started hidden
# had it within 90 s.
# P6_IDLE_SECONDS shortens the wait for a quick run of the script.
idle_seconds=${P6_IDLE_SECONDS:-300}

# Starts Jugi.app on the home of fixture $1 as opening it in the Finder does, but in the background, so that it does not
# take the focus from the app in front, and waits for the normal look.
launch() {
    open -n -g "$bundle" --env "JUGI_HOME=$work/$1/home" --env "CFFIXED_USER_HOME=$work/$1/user" \
        --args --state-file "$work/$1/state.json" >>"$work/output.log" 2>&1 && wait_until 60 look_in "$1" normal
}

# Ends a run of gh-check blocked in fixture $1 and prints how many seconds later the state file showed the attention look.
block_delay() {
    jugi_in "$1" run gh-check >>"$work/output.log" 2>&1
    ended=$(now)
    wait_until 60 look_in "$1" attention && echo "$(now) - $ended" | bc -l | xargs printf '%.2f'
}

# The priority of process $1 and the role that runningboard last gave it, such as UserInteractive or Background.
nap_state() {
    role=$(/usr/bin/log show --last "$((idle_seconds / 60 + 5))m" --style compact \
        --predicate "process == \"runningboardd\" AND eventMessage CONTAINS \":$1] Set darwin role to\"" 2>/dev/null |
        sed -n 's/.*Set darwin role to: //p' | tail -n 1)
    echo "priority $(ps -o pri= -p "$1" | xargs), role ${role:-unknown}"
}

if ! bundle=$(sh "$root/scripts/bundle-app.sh" "$work/bundle" 2>>"$work/output.log"); then
    bundle=""
    fail "scripts/bundle-app.sh did not make Jugi.app"
else
    # Writes the icon that macOS shows for the app $1 to the PNG $2, and fails when it is the icon of an app without one.
    cat >"$work/app-icon.swift" <<'EOF'
import AppKit

func png(_ icon: NSImage) -> Data {
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 256, pixelsHigh: 256, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
        isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    icon.draw(in: NSRect(x: 0, y: 0, width: 256, height: 256))
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

let shown = png(NSWorkspace.shared.icon(forFile: CommandLine.arguments[1]))
try shown.write(to: URL(filePath: CommandLine.arguments[2]))
exit(shown == png(NSWorkspace.shared.icon(for: .applicationBundle)) ? 1 : 0)
EOF
    if swift "$work/app-icon.swift" "$bundle" "$renders/app-icon.png" >>"$work/output.log" 2>&1; then
        pass "macOS shows Jugi.app with its own icon, not the icon of an app without one"
    else
        fail "macOS shows Jugi.app with the icon of an app without one, or the icon could not be drawn"
    fi
    for fixture in fresh napping; do
        add "$fixture" gh-check "GitHub check" --weekdays 08:30 --precheck "$blocking"
        scheduler_on "$fixture"
    done
    fresh=""
    napping=""
    if launch fresh; then
        fresh_state=$(nap_state "$(launched fresh)")
        fresh=$(block_delay fresh)
    fi
    pid=$(launched fresh) && kill $pid
    if launch napping; then
        # In the background under wait, because a trap runs only after the command in the foreground ends.
        sleep "$idle_seconds" &
        idler=$!
        wait "$idler"
        idler=""
        napping_state=$(nap_state "$(launched napping)")
        napping=$(block_delay napping)
    fi
    if [ -z "$fresh" ] || [ -z "$napping" ]; then
        fail "Jugi.app started through LaunchServices did not show a block within 60 s: '${fresh:-none}' s just after it started, '${napping:-none}' s after $idle_seconds s idle"
    elif [ "$(echo "$napping > 2" | bc -l)" = 1 ]; then
        fail "Jugi.app started through LaunchServices showed a block $fresh s after the run ended just after it started ($fresh_state), but $napping s after $idle_seconds s idle ($napping_state)"
    else
        pass "Jugi.app started through LaunchServices showed a block $fresh s after the run ended just after it started ($fresh_state), and $napping s after $idle_seconds s idle ($napping_state)"
    fi
    for fixture in fresh napping; do
        pid=$(launched "$fixture") && kill $pid
    done
    if wait_until 10 sh -c "! pgrep -f -- '--state-file $work/fresh/state.json' >/dev/null && ! pgrep -f -- '--state-file $work/napping/state.json' >/dev/null"; then
        pass "no Jugi.app that the script started through LaunchServices is alive"
    else
        fail "a Jugi.app that the script started through LaunchServices is still alive"
    fi
fi

renders_to_remove=""
echo "Renders:"
for fixture in idle running attention broken sched; do
    for picture in $(pictures "$fixture"); do
        echo "  $renders/$fixture/$picture.png"
    done
done
[ -s "$renders/app-icon.png" ] && echo "  $renders/app-icon.png"
[ "$failures" -eq 0 ]
