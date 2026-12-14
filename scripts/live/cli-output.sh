#!/bin/sh
# Live checks for what the command line prints: tables whose cells stay on one line, the Running line of jugi run
# through a pipe, the messages of jugi run and jugi edit, what jugi run, jugi run --dry-run, jugi show, and jugi list
# print for a block with a fix and one without, the fix that jugi doctor prints for a block, jugi logs with and without --raw and --stderr, jugi edit
# --add-extra-arg, a login block that an earlier build wrote, commands that cannot write their warnings or output, as
# on a full disk, jugi add over what a removal left, jugi pause and jugi resume of several jobs, the errors of two runs
# that fail at once in one file, what each command prints and refuses for a command job, which runs a shell command in
# place of an agent, jugi add and jugi edit of a Codex job that would set its sandbox mode twice, the steps
# of a Codex sandbox block and the rm, chmod, mv, jugi pause, and jugi resume that jugi gives for a home whose path a
# shell would split pasted into sh, bash, and zsh, and the messages of the scheduler commands, those for a home on a
# disk mounted read-only and for a home whose scheduler folder links onto a full disk among them. Fake agents stand in
# for Claude Code and Codex, so no real agent starts. The one launchd entry
# that it loads, for a temporary home, lies in a user home of its own, which CFFIXED_USER_HOME gives jugi, and it boots
# that entry out. Runs against fresh temporary homes, so it never changes ~/.jugi or ~/Library/LaunchAgents, and
# detaches the disk images it attaches. CI runs it. Set JUGI to a jugi binary to check that binary instead of a release
# build of this checkout.
set -u

root=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d)
images=""
loaded=""
trap '[ -z "$loaded" ] || launchctl bootout "gui/$(id -u)/$loaded" >/dev/null 2>&1
for mount in $images; do hdiutil detach -quiet -force "$mount"; done; rm -rf "$work"' EXIT
trap 'exit 130' INT TERM HUP
export JUGI_HOME="$work/home"
mkdir -p "$work/bin" "$work/cwd"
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

has() {
    grep -qF -- "$2" "$1"
}

lacks() {
    ! grep -qF -- "$2" "$1"
}

# The name that Foundation's resolvingSymlinksInPath gives folder $1: every link followed, without the /private that
# /var and /tmp lead into, so that the checks hold for a temporary folder under either.
resolved() {
    (cd "$1" && pwd -P) | sed -E 's#^/private/(var|tmp)/#/\1/#'
}

# Reads a value from a JSON file. Prints nothing when the value is missing.
field() {
    plutil -extract "$2" raw -o - "$1" 2>/dev/null
}

# Reads value $3 of job $2 from the output of jugi list --json in file $1.
job_field() {
    i=0
    while id=$(field "$1" "$i.id"); do
        if [ "$id" = "$2" ]; then
            field "$1" "$i.$3"
            return
        fi
        i=$((i + 1))
    done
}

# Creates the disk image $1 with the options after $2, and attaches it at $2.
attach() {
    image=$1
    mount=$2
    shift 2
    quiet hdiutil create -quiet "$@" "$image" || return 1
    mkdir -p "$mount"
    quiet hdiutil attach -quiet -nobrowse -mountpoint "$mount" "$image" || return 1
    images="$images $mount"
}

# Checks the table in file $1: every row is one line, every cell starts at the column of the cell above it, and each
# column=width pair after it bounds that column, counted from 0, in terminal columns. A wide character takes two.
table_ok() {
    python3 - "$@" <<'EOF'
import sys, unicodedata
def columns(character):
    if unicodedata.category(character) in ("Mn", "Me", "Cf"):
        return 0
    return 2 if unicodedata.east_asian_width(character) in ("W", "F") else 1
def cells(line):
    found, x, spaces, start, end = [], 0, 0, None, 0
    for character in line:
        if character == " ":
            spaces += 1
        else:
            if start is None or spaces >= 2:
                if start is not None:
                    found.append((start, end - start))
                start = x
            spaces, end = 0, x + columns(character)
        x += columns(character)
    return found + [(start, end - start)]
lines = open(sys.argv[1], encoding="utf-8").read().splitlines()
limits = dict(tuple(map(int, pair.split("="))) for pair in sys.argv[2:])
rows = [cells(line) for line in lines]
problems = [f"line {n + 1} is not lined up with line 1: {lines[n]}" for n, row in enumerate(rows)
            if [start for start, _ in row] != [start for start, _ in rows[0]]]
problems += [f"line {n + 1}, column {column} takes {row[column][1]} columns, more than {limit}"
             for n, row in enumerate(rows) for column, limit in limits.items() if row[column][1] > limit]
print("\n".join(problems), file=sys.stderr)
sys.exit(1 if problems or not lines else 0)
EOF
}

# Runs jugi with its standard output and error on a terminal, and prints what it wrote.
in_terminal() {
    python3 - "$jugi" "$@" <<'EOF'
import os, pty, sys
pid, terminal = pty.fork()
if pid == 0:
    os.execv(sys.argv[1], sys.argv[1:])
output = b""
while True:
    try:
        data = os.read(terminal, 65536)
    except OSError:
        break
    if not data:
        break
    output += data
os.waitpid(pid, 0)
sys.stdout.buffer.write(output.replace(b"\r\n", b"\n"))
EOF
}

if [ -n "${JUGI:-}" ]; then
    jugi=$JUGI
elif quiet swift build --package-path "$root" -c release --product jugi; then
    echo "PASS release build"
    jugi="$(swift build --package-path "$root" -c release --show-bin-path)/jugi"
else
    echo "FAIL release build"
    cat "$work/output.log"
    exit 1
fi

# Stands in for Claude Code: logged in, and reports what $REPORT_FILE holds, once $GO_FILE exists when that is set. It
# writes what $STDERR_FILE holds to its error output.
cat >"$work/bin/claude" <<'EOF'
#!/bin/sh
if [ "$1" = auth ]; then echo '{"loggedIn": true}'; exit 0; fi
cat >/dev/null
if [ -n "${STDERR_FILE:-}" ]; then cat "$STDERR_FILE" >&2; fi
if [ -n "${GO_FILE:-}" ]; then
    i=0
    while [ ! -e "$GO_FILE" ] && [ "$i" -lt 300 ]; do sleep 0.1; i=$((i + 1)); done
fi
cat "$REPORT_FILE"
EOF
chmod +x "$work/bin/claude"
platform="사내 기록 게이트웨이, an invented records gateway of a cooperative, mirror seven"
detail="명령을 한 번 실행했지만 기록 게이트웨이가 로그인 화면만 돌려주어서 지난주 기록을 읽지 못했습니다. The gateway answered every request with its login page, so the digest could not read the records of last week. Sign in to the gateway in a browser, check that the account can still read the records, and then run the job again so that it collects what it needs."
summary="다이제스트를 썼습니다. 지난주 기록 열두 건을 읽고 바뀐 점 세 가지를 정리했습니다. Wrote the digest of twelve records and listed three changes."
model="an-invented-model-with-a-rather-long-name-2026-12"
printf '%s\n' "{\"type\":\"result\",\"is_error\":false,\"terminal_reason\":\"completed\",\"result\":\"blocked\",\"structured_output\":{\"outcome\":\"blocked\",\"blocked_reason\":\"authentication\",\"blocked_on\":\"$platform\",\"summary\":\"$detail\"},\"session_id\":\"s\",\"total_cost_usd\":0.01}" >"$work/blocked.json"
printf '%s\n' "{\"type\":\"result\",\"is_error\":false,\"terminal_reason\":\"completed\",\"result\":\"done\",\"structured_output\":{\"outcome\":\"completed\",\"blocked_reason\":\"none\",\"blocked_on\":\"\",\"summary\":\"$summary\"},\"session_id\":\"s\",\"total_cost_usd\":0.01}" >"$work/done.json"

check "add of a job whose run will be blocked exits 0" quiet "$jugi" add blocked-job --hourly --cwd "$work/cwd" \
    --prompt "Collect the records." --model "$model" \
    --env "PATH=$work/bin:/usr/bin:/bin" --env "REPORT_FILE=$work/blocked.json" --env "GO_FILE=$work/go"
check "add of a job whose run will succeed exits 0" quiet "$jugi" add done-job --hourly --cwd "$work/cwd" \
    --prompt "Write the digest." --env "PATH=$work/bin:/usr/bin:/bin" --env "REPORT_FILE=$work/done.json"

# The fake agent waits for $work/go, so the run is still going while the Running line is looked for.
{
    "$jugi" run blocked-job
    echo $? >"$work/run.code"
} 2>>"$work/output.log" | cat >"$work/run.out" &
seen=no
i=0
while [ "$i" -lt 100 ]; do
    if grep -q "^Running blocked-job with claude" "$work/run.out"; then
        seen=yes
        break
    fi
    sleep 0.1
    i=$((i + 1))
done
touch "$work/go"
wait
check "jugi run through a pipe shows the Running line while the agent works" is_equal "$seen" yes
check "jugi run of the blocked job exits 2" is_equal "$(cat "$work/run.code")" 2
check "jugi run of the other job exits 0" quiet "$jugi" run done-job

"$jugi" runs blocked-job >"$work/runs.out" 2>>"$work/output.log"
grep -v "to read it in full\.$" "$work/runs.out" >"$work/runs-table.txt"
check "jugi runs: one line per run, lined up, OUTCOME at most 55 columns" table_ok "$work/runs-table.txt" 4=55
check "jugi runs: the cut outcome ends in …" grep -q "…$" "$work/runs-table.txt"
check "jugi runs: it names the command that prints an outcome in full" \
    has "$work/runs.out" "An outcome that ends in … is cut short. Run jugi logs blocked-job <run> to read it in full."
run=$(sed -n 2p "$work/runs.out" | cut -d " " -f 1)
"$jugi" logs blocked-job "$run" 2>>"$work/output.log" | head -n 1 >"$work/logs.out"
check "jugi logs <job> <run>: its first line holds the whole platform name" has "$work/logs.out" "$platform"
check "jugi logs <job> <run>: its first line holds the whole detail" has "$work/logs.out" "$detail"
"$jugi" runs done-job >"$work/done-runs.out" 2>>"$work/output.log"
grep -v "to read it in full\.$" "$work/done-runs.out" >"$work/done-runs-table.txt"
check "jugi runs: an outcome with wide characters is cut to at most 55 columns and lined up" \
    table_ok "$work/done-runs-table.txt" 4=55
check "jugi runs: that outcome ends in …" grep -q "…$" "$work/done-runs-table.txt"
run=$(sed -n 2p "$work/done-runs.out" | cut -d " " -f 1)
"$jugi" logs done-job "$run" 2>>"$work/output.log" | head -n 1 >"$work/logs.out"
check "jugi logs <job> <run>: its first line holds the whole summary" has "$work/logs.out" "$summary"

# A stream opened only to read fails every write, as on a full disk. A warning that jugi open --print, jugi add, or
# jugi edit cannot write must not crash it, and jugi logs --raw that cannot write the log says why.
: >"$work/read-only"
"$jugi" open done-job --print 2>"$work/err" >/dev/null
check "jugi open --print of a job with an env warns that the command leaves it out" has "$work/err" \
    "Warning: This command leaves out the variables that the job's env sets: PATH, REPORT_FILE."
"$jugi" open done-job --print >/dev/null 2<"$work/read-only"
code=$?
check "jugi open --print whose warning cannot be written exits 0 instead of crashing" is_equal "$code" 0
warn_home="$work/warn-home"
JUGI_HOME="$warn_home" "$jugi" add warned --hourly --cwd "$work/cwd" --prompt "Say hello." --effort turbo \
    --env "PATH=$work/bin:/usr/bin:/bin" >/dev/null 2<"$work/read-only"
code=$?
check "jugi add whose warning cannot be written exits 0 instead of crashing" is_equal "$code" 0
JUGI_HOME="$warn_home" "$jugi" edit warned --effort turbo-max >/dev/null 2<"$work/read-only"
code=$?
check "jugi edit whose warning cannot be written exits 0 instead of crashing" is_equal "$code" 0
JUGI_HOME="$warn_home" "$jugi" edit warned --effort turbo 2>"$work/err" >/dev/null
check "jugi edit of an effort that the agent does not know warns" has "$work/err" "Warning: claude does not know the effort 'turbo'."
"$jugi" logs done-job "$run" --raw 1<"$work/read-only" 2>"$work/err"
code=$?
check "jugi logs --raw that cannot write the log exits 1 instead of crashing" is_equal "$code" 1
check "and says why" has "$work/err" "Error: Cannot write events.jsonl to standard output: Bad file descriptor."

"$jugi" show blocked-job >"$work/show.out" 2>>"$work/output.log"
sed -n '/^Newest runs:$/,$p' "$work/show.out" | sed 1d | grep -v "to read it in full\.$" >"$work/show-table.txt"
check "jugi show: one line per newest run, lined up, OUTCOME at most 55 columns" table_ok "$work/show-table.txt" 4=55
check "jugi show: it names the command that prints an outcome in full" \
    has "$work/show.out" "An outcome that ends in … is cut short. Run jugi logs blocked-job <run> to read it in full."
check "jugi show: its status sentence holds the whole platform name" has "$work/show.out" "$platform"
check "jugi show: its status sentence holds the whole detail" has "$work/show.out" "$detail"
check "jugi show: it prints the whole model" has "$work/show.out" "$model"

"$jugi" list >"$work/list.out" 2>>"$work/output.log"
grep -v "to read it in full\.$" "$work/list.out" >"$work/list-table.txt"
check "jugi list: one line per job, lined up, LAST RUN at most 48 and AGENT at most 30 columns" \
    table_ok "$work/list-table.txt" 3=48 4=30
check "jugi list: it names the command that prints a cut cell in full" \
    has "$work/list.out" "A cell that ends in … is cut short. Run jugi show <id> to read it in full."

for command in "list" "runs blocked-job" "show blocked-job"; do
    # shellcheck disable=SC2086
    in_terminal $command >"$work/terminal.out" 2>&1
    # shellcheck disable=SC2086
    "$jugi" $command >"$work/pipe.out" 2>&1
    check "jugi $command prints the same on a terminal and through a pipe" cmp -s "$work/terminal.out" "$work/pipe.out"
done
"$jugi" runs blocked-job --json >"$work/runs.json" 2>>"$work/output.log"
check "jugi runs --json keeps the whole detail" is_equal "$(field "$work/runs.json" 0.record.outcome.detail)" "$detail"
"$jugi" list --json >"$work/list.json" 2>>"$work/output.log"
check "jugi list --json keeps the whole model" is_equal "$(field "$work/list.json" 0.model)" "$model"

"$jugi" run blocked-job --scheduled-for tomorrow >/dev/null 2>"$work/err"
code=$?
check "jugi run with a --scheduled-for that is not a time exits 64" is_equal "$code" 64
check "its error says what --scheduled-for needs" has "$work/err" "Error: --scheduled-for needs an ISO 8601 time in UTC"
check "the usage after it is jugi run's" has "$work/err" "Usage: jugi run <id>"
"$jugi" run --help 2>&1 | tr '\n' ' ' | tr -s ' ' >"$work/help.out"
check "jugi run --help says what exit code 3 covers" has "$work/help.out" \
    "3 nothing ran (skipped, already claimed, not enabled, armed at or after the fire time, or no job has that id)"
"$jugi" run no-such-job >/dev/null 2>&1
code=$?
check "jugi run of a job that does not exist exits 3" is_equal "$code" 3

"$jugi" edit blocked-job --name "Blocked job" >"$work/edit.out" 2>>"$work/output.log"
check "jugi edit of a job that needs attention says that it waits for jugi run" \
    has "$work/edit.out" "Updated blocked-job. It needs attention, so it waits until you run it with jugi run blocked-job."
check "and it does not name a next run" lacks "$work/edit.out" "runs next at"
"$jugi" list --json >"$work/list.json" 2>>"$work/output.log"
check "jugi list agrees: the job needs attention" is_equal "$(field "$work/list.json" 0.status.kind)" needsAttention

mkdir -p "$JUGI_HOME/jobs/left-over"
printf 'Say hello.\n' >"$JUGI_HOME/jobs/left-over/prompt.md"
"$jugi" add left-over --hourly --cwd "$work/cwd" --prompt "Say hello." >/dev/null 2>"$work/err"
code=$?
check "jugi add over a job folder without job.json exits 1" is_equal "$code" 1
check "its error names the folder" has "$work/err" "$JUGI_HOME/jobs/left-over"
check "its error points to jugi rm" has "$work/err" "Remove it with jugi rm left-over"
"$jugi" list --json >"$work/list.json" 2>>"$work/output.log"
check "jugi list does not list the leftover" is_equal "$(field "$work/list.json" 2.id)" ""
"$jugi" rm left-over >"$work/rm.out" 2>>"$work/output.log"
check "jugi rm removes what was left" has "$work/rm.out" "Removed what was left of left-over."
check "jugi add then succeeds" quiet "$jugi" add left-over --hourly --cwd "$work/cwd" --prompt "Say hello."

# A scheduled run that does not start says why and exits 3: a fire time at or before the moment the job was armed, a
# paused job, and a fire time that another attempt already claimed.
check "add of a job for the scheduled runs exits 0" quiet "$jugi" add waits-job --hourly --cwd "$work/cwd" \
    --prompt "Write the digest." --env "PATH=$work/bin:/usr/bin:/bin" --env "REPORT_FILE=$work/done.json"
armed=$(field "$JUGI_HOME/jobs/waits-job/job.json" armedAt)
"$jugi" run waits-job --scheduled-for "$armed" >"$work/out" 2>>"$work/output.log"
code=$?
check "a scheduled run for the moment the job was added exits 3" is_equal "$code" 3
check "it says that jugi does not run a fire time at or before that moment" has "$work/out" \
    "waits-job was added, resumed, or rescheduled at or after $armed, so jugi does not run that fire time. Start a run now with jugi run waits-job."
next=$(date -u -v+1H +%Y-%m-%dT%H:00:00Z)
quiet "$jugi" pause waits-job
"$jugi" run waits-job --scheduled-for "$next" >"$work/out" 2>>"$work/output.log"
code=$?
check "a scheduled run of a paused job exits 3" is_equal "$code" 3
check "it says that the job is paused and how to turn it back on" has "$work/out" \
    "waits-job is paused, so its scheduled run did not start. Turn it back on with jugi resume waits-job."
quiet "$jugi" resume waits-job
check "the first scheduled run for a fire time exits 0" quiet "$jugi" run waits-job --scheduled-for "$next"
"$jugi" run waits-job --scheduled-for "$next" >"$work/out" 2>>"$work/output.log"
code=$?
check "a second scheduled run for that fire time exits 3" is_equal "$code" 3
check "it says that another attempt already started that run" has "$work/out" \
    "Another attempt already started the run of waits-job for $next, so this one did not."

# jugi pause and jugi resume take several ids, as the fix for a link at runs/ gives them. A job that fails does not keep
# the others from it, and the command then exits 1. An id that is not valid stops the command before it changes a job.
enabled() {
    field "$JUGI_HOME/jobs/$1/job.json" enabled
}
for id in first-of-many second-of-many; do
    quiet "$jugi" add "$id" --hourly --cwd "$work/cwd" --prompt "Say hello."
done
"$jugi" pause first-of-many no-such-job second-of-many >"$work/out" 2>"$work/err"
code=$?
check "jugi pause of two jobs and of one that does not exist exits 1" is_equal "$code" 1
check "and pauses the two jobs" is_equal "$(enabled first-of-many) $(enabled second-of-many)" "false false"
check "and says so for each of them" has "$work/out" "Paused second-of-many. Run jugi resume second-of-many to turn it back on."
check "and says that there is no job named no-such-job" has "$work/err" "There is no job named no-such-job."
"$jugi" resume first-of-many 'Not An Id' >>"$work/output.log" 2>"$work/err"
code=$?
check "jugi resume with an id that is not valid exits 1" is_equal "$code" 1
check "and resumes no job" is_equal "$(enabled first-of-many)" false
"$jugi" resume first-of-many second-of-many >"$work/out" 2>>"$work/output.log"
code=$?
check "jugi resume of two jobs exits 0" is_equal "$code" 0
check "and resumes both" is_equal "$(enabled first-of-many) $(enabled second-of-many)" "true true"
check "and says when each runs next" has "$work/out" "Resumed second-of-many. It runs next at"
for id in first-of-many second-of-many; do
    quiet "$jugi" rm "$id"
done

# The runs that a tick starts share tick.log, so each jugi writes its error in one piece. Here two runs behind a link at
# runs/ fail at the same moment, ten times, into one file.
together="$work/together"
for id in first second; do
    quiet env JUGI_HOME="$together" "$jugi" add "$id" --hourly --cwd "$work/cwd" --prompt "Say hello."
done
mkdir -p "$work/together-elsewhere"
ln -s "$work/together-elsewhere" "$together/runs"
: >"$work/together.log"
i=0
while [ "$i" -lt 10 ]; do
    JUGI_HOME="$together" "$jugi" run first >/dev/null 2>>"$work/together.log" &
    first=$!
    JUGI_HOME="$together" "$jugi" run second >/dev/null 2>>"$work/together.log" &
    wait "$first" "$!"
    i=$((i + 1))
done
check "two jugi runs that fail at once write their errors to one file as 20 whole lines" is_equal \
    "$(grep -c '^Error: .* link the whole jugi home instead\.$' "$work/together.log") $(wc -l <"$work/together.log" | tr -d ' ')" "20 20"

# What each command prints for a block without a fix: the blocked job's block names a platform that jugi knows nothing
# about.
check "jugi run of a block without a fix says to fix that" has "$work/run.out" "Fix that, then run jugi run blocked-job."
check "jugi show of it says the same" has "$work/show.out" "Fix that, then run jugi run blocked-job."
"$jugi" show blocked-job --json >"$work/show.json" 2>>"$work/output.log"
check "jugi show --json has no fix in the status or in the run" \
    is_equal "$(field "$work/show.json" status.kind)|$(field "$work/show.json" status.fix)|$(field "$work/show.json" runs.0.record.outcome.fix)" "needsAttention||"
"$jugi" list --json >"$work/list.json" 2>>"$work/output.log"
check "jugi list --json has no fix in the status" is_equal "$(job_field "$work/list.json" blocked-job status.fix)" ""

# What each command prints for a block with a fix. The run's last call was denied by Claude Code's rules, so the block
# is on Claude Code permissions, and its fix names the rule that allows the call. The stream holds coloured text and a
# line that is not JSON, and the agent writes coloured error output: jugi logs cleans what it shows, and --raw and
# --stderr print the files as they are.
esc=$(printf '\033')
bell=$(printf '\007')
{
    echo '{"type":"system","subtype":"init","session_id":"s","mcp_servers":[]}'
    echo '{"type":"assistant","message":{"id":"msg_1","content":[{"type":"text","text":"\u001b[1mMarking\u001b[0m the folder\u0007."}]}}'
    echo '{"type":"assistant","message":{"id":"msg_1","content":[{"type":"tool_use","id":"toolu_1","name":"Bash","input":{"command":"touch notes.txt","description":"Mark it"}}]}}'
    echo '{"type":"system","subtype":"permission_denied","tool_name":"Bash","tool_use_id":"toolu_1","message":"touch needs approval."}'
    echo '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"toolu_1","is_error":true,"content":"touch needs approval."}]}}'
    printf '%s[31mnot JSON%s[0m%s\n' "$esc" "$esc" "$bell"
    echo '{"type":"assistant","message":{"id":"msg_2","content":[{"type":"tool_use","id":"toolu_2","name":"StructuredOutput","input":{"outcome":"blocked"}}]}}'
    echo '{"type":"result","is_error":false,"terminal_reason":"completed","result":"","session_id":"s","total_cost_usd":0.01,"structured_output":{"outcome":"blocked","blocked_reason":"permission","blocked_on":"Bash tool","summary":"touch notes.txt needs approval, and nobody can give it in this run."},"permission_denials":[{"tool_name":"Bash","tool_use_id":"toolu_1","tool_input":{"command":"touch notes.txt","description":"Mark it"}}]}'
} >"$work/rules.json"
printf '%s[33mwarning%s[0m: the cache is cold\n' "$esc" "$esc" >"$work/stderr.txt"
quiet "$jugi" add rules-job --hourly --cwd "$work/cwd" --prompt "Mark the folder." --permission manual \
    --extra-arg=--max-turns --extra-arg=3 \
    --env "PATH=$work/bin:/usr/bin:/bin" --env "REPORT_FILE=$work/rules.json" --env "STDERR_FILE=$work/stderr.txt"
"$jugi" run rules-job >"$work/rules-run.out" 2>>"$work/output.log"
fix="To allow it, run jugi edit rules-job --add-extra-arg=--allowedTools --add-extra-arg='Bash(touch notes.txt)'."
summary="touch notes.txt needs approval, and nobody can give it in this run."
check "jugi run of a block with a fix prints the fix" \
    has "$work/rules-run.out" "Blocked on Claude Code permissions (permission): $summary $fix Then run jugi run rules-job."
"$jugi" show rules-job >"$work/rules-show.out" 2>>"$work/output.log"
check "jugi show of it prints the same fix" \
    has "$work/rules-show.out" "was blocked on Claude Code permissions (permission): $summary $fix Then run jugi run rules-job."
"$jugi" show rules-job --json >"$work/show.json" 2>>"$work/output.log"
check "jugi show --json holds the fix in the status and in the run" \
    is_equal "$(field "$work/show.json" status.fix)|$(field "$work/show.json" runs.0.record.outcome.fix)" "$fix|$fix"
"$jugi" list --json >"$work/list.json" 2>>"$work/output.log"
check "jugi list --json holds the fix in the status" is_equal "$(job_field "$work/list.json" rules-job status.fix)" "$fix"
"$jugi" list >"$work/list.out" 2>>"$work/output.log"
check "jugi list names the block" has "$work/list.out" "blocked on Claude Code permissi"
check "and leaves the fix to jugi show" lacks "$work/list.out" "To allow it"

run=$(field "$work/show.json" status.runId)
folder="$JUGI_HOME/runs/rules-job/$run"
"$jugi" logs rules-job >"$work/logs.out" 2>>"$work/output.log"
check "jugi logs shows the agent's text" has "$work/logs.out" "Marking the folder"
check "jugi logs shows no escape character" lacks "$work/logs.out" "$esc"
check "jugi logs shows no bell character" lacks "$work/logs.out" "$bell"
"$jugi" logs rules-job --raw >"$work/raw.out" 2>>"$work/output.log"
check "jugi logs --raw prints events.jsonl byte for byte" cmp -s "$work/raw.out" "$folder/events.jsonl"
check "and that file holds the escape characters" has "$work/raw.out" "$esc"
"$jugi" logs rules-job --stderr >"$work/stderr.out" 2>>"$work/output.log"
check "jugi logs --stderr prints stderr.log byte for byte" cmp -s "$work/stderr.out" "$folder/stderr.log"
check "and that file holds the escape characters" has "$work/stderr.out" "$esc"

# jugi edit --add-extra-arg adds to the job's extra arguments, so following the fix keeps --max-turns 3, and the next
# block does not name the rule again.
edit=$(echo "$fix" | sed 's/^To allow it, run //; s/\.$//')
eval "quiet \"\$jugi\" ${edit#jugi }"
"$jugi" show rules-job --json >"$work/show.json" 2>>"$work/output.log"
check "jugi edit --add-extra-arg adds to the extra arguments" is_equal \
    "$(field "$work/show.json" job.extraArgs.0) $(field "$work/show.json" job.extraArgs.1) $(field "$work/show.json" job.extraArgs.2) $(field "$work/show.json" job.extraArgs.3)" \
    "--max-turns 3 --allowedTools Bash(touch notes.txt)"
"$jugi" run rules-job >"$work/rules-run.out" 2>>"$work/output.log"
check "the next block says that the job allows the call already" has "$work/rules-run.out" \
    "The job already allows Bash(touch notes.txt) with --allowedTools, so something outside the job's settings denied the call"

# A block whose platform and detail hold escape sequences prints as plain words in jugi run, jugi show, and jugi list.
# jugi cleans an outcome when it records it, so every command that prints the block prints plain text.
echo '{"type":"result","is_error":false,"terminal_reason":"completed","result":"","session_id":"s","total_cost_usd":0.01,"structured_output":{"outcome":"blocked","blocked_reason":"authentication","blocked_on":"\u001b[31mRed\u001b[0m CLI","summary":"The \u001b[1mRed\u001b[0m CLI asks for a login."}}' \
    >"$work/coloured.json"
quiet "$jugi" add coloured-block --hourly --cwd "$work/cwd" --prompt "Read the red records." \
    --env "PATH=$work/bin:/usr/bin:/bin" --env "REPORT_FILE=$work/coloured.json"
"$jugi" run coloured-block >"$work/coloured-run.out" 2>>"$work/output.log"
check "jugi run prints a coloured block as plain words" has "$work/coloured-run.out" \
    "Blocked on Red CLI (authentication): The Red CLI asks for a login. Fix that, then run jugi run coloured-block."
"$jugi" show coloured-block >"$work/coloured-show.out" 2>>"$work/output.log"
check "jugi show prints it as plain words" has "$work/coloured-show.out" \
    "was blocked on Red CLI (authentication): The Red CLI asks for a login. Fix that, then run jugi run coloured-block."
"$jugi" list >"$work/coloured-list.out" 2>>"$work/output.log"
check "jugi list prints it as plain words" has "$work/coloured-list.out" "blocked on Red CLI (authentication)"
cat "$work/coloured-run.out" "$work/coloured-show.out" "$work/coloured-list.out" >"$work/coloured.out"
check "and none of them prints an escape character" lacks "$work/coloured.out" "$esc"

# The precheck's output, which jugi logs shows when the agent did not start, is cleaned too. The block of a precheck is
# on the precheck's command, which here holds escape characters itself, and jugi run and jugi list print it plain.
quiet "$jugi" add coloured-precheck --hourly --cwd "$work/cwd" --prompt "Say hello." --env "PATH=$work/bin:/usr/bin:/bin" \
    --precheck "printf '${esc}[31mThe mirror is down.${esc}[0m\n'; exit 1"
"$jugi" run coloured-precheck >"$work/coloured-run.out" 2>>"$work/output.log"
check "jugi run prints the block of a coloured precheck as plain words" has "$work/coloured-run.out" \
    "Blocked on printf 'The mirror is down.\\n'; exit 1 (precheck): The mirror is down. Fix that, then run jugi run coloured-precheck."
"$jugi" list >"$work/coloured-list.out" 2>>"$work/output.log"
cat "$work/coloured-run.out" "$work/coloured-list.out" >"$work/coloured.out"
check "and jugi run and jugi list print no escape character for it" lacks "$work/coloured.out" "$esc"
"$jugi" logs coloured-precheck >"$work/logs.out" 2>>"$work/output.log"
check "jugi logs shows the precheck's output" has "$work/logs.out" "The mirror is down."
check "without its escape characters" lacks "$work/logs.out" "$esc"
"$jugi" show coloured-precheck --json >"$work/show.json" 2>>"$work/output.log"
check "which precheck.log holds" \
    has "$JUGI_HOME/runs/coloured-precheck/$(field "$work/show.json" status.runId)/precheck.log" "$esc"

# A dry run of a job whose agent is logged out would end on a block that has a fix, and the dry run prints the fix after
# the detail, as jugi run does. A dry run stops before the precheck, so the only block that it can end on is the login
# block. One that ends on a failure prints its message alone.
mkdir -p "$work/logged-out"
sed 's/"loggedIn": true/"loggedIn": false/' "$work/bin/claude" >"$work/logged-out/claude"
chmod +x "$work/logged-out/claude"
quiet "$jugi" add logged-out --hourly --cwd "$work/cwd" --prompt "Say hello." --env "PATH=$work/logged-out:/usr/bin:/bin"
"$jugi" run logged-out --dry-run >/dev/null 2>"$work/err"
code=$?
check "jugi run --dry-run of a job whose agent is logged out exits 2" is_equal "$code" 2
check "its error is the block's detail and then its fix" has "$work/err" \
    "Error: The run would end before the agent starts: blocked on Claude Code (authentication): claude auth status --json says it is not logged in. Log in with claude auth login, or run claude and use /login."
"$jugi" run logged-out >"$work/run.out" 2>>"$work/output.log"
check "jugi run of that job prints the same fix" has "$work/run.out" \
    "Blocked on Claude Code (authentication): claude auth status --json says it is not logged in. Log in with claude auth login, or run claude and use /login. Then run jugi run logged-out."

# An earlier build of jugi put the block of the agent's own login on "Claude Code login". jugi reads such a run.json as
# on the agent's name and leaves the file as it is.
old_run=$(ls "$JUGI_HOME"/runs/logged-out/*/run.json | tail -n 1)
sed 's/"on": "Claude Code"/"on": "Claude Code login"/' "$old_run" >"$work/old-run.json" && cp "$work/old-run.json" "$old_run"
check "a run.json that an earlier build wrote puts the login block on Claude Code login" has "$old_run" '"on": "Claude Code login"'
"$jugi" show logged-out >"$work/old-show.out" 2>>"$work/output.log"
check "jugi show prints that block on the agent's name" has "$work/old-show.out" "blocked on Claude Code (authentication)"
check "and never on Claude Code login" lacks "$work/old-show.out" "Claude Code login"
check "and leaves the file as it is" has "$old_run" '"on": "Claude Code login"'

# jugi doctor prints the fix too, in a home of its own with only that job: on the agent's line for the dry run, and on
# the job's line for the run that the login blocked.
login_home="$work/doctor-login-home"
quiet env JUGI_HOME="$login_home" "$jugi" add logged-out --hourly --cwd "$work/cwd" --prompt "Say hello." --env "PATH=$work/logged-out:/usr/bin:/bin"
quiet env JUGI_HOME="$login_home" "$jugi" run logged-out
JUGI_HOME="$login_home" "$jugi" doctor >"$work/doctor.out" 2>&1
check "jugi doctor gives the dry run of a logged-out agent its fix, then says to run it again" has "$work/doctor.out" \
    "logged-out: blocked on Claude Code (authentication): claude auth status --json says it is not logged in. Log in with claude auth login, or run claude and use /login. Then run jugi doctor again."
check "and gives the job whose run that login blocked the same fix, then says to run the job again" has "$work/doctor.out" \
    "was blocked on Claude Code (authentication): claude auth status --json says it is not logged in. Log in with claude auth login, or run claude and use /login. Then run jugi run logged-out."
JUGI_HOME="$login_home" "$jugi" doctor --json >"$work/doctor.json" 2>>"$work/output.log"
check "jugi doctor --json gives that job its fix" is_equal "$(field "$work/doctor.json" jobs.0.fix)" \
    "Log in with claude auth login, or run claude and use /login."
mkdir -p "$work/gone"
quiet "$jugi" add gone --hourly --cwd "$work/gone" --prompt "Say hello." --env "PATH=$work/bin:/usr/bin:/bin"
rmdir "$work/gone"
"$jugi" run gone --dry-run >/dev/null 2>"$work/err"
code=$?
check "jugi run --dry-run of a job whose working folder is gone exits 1" is_equal "$code" 1
check "its error is the failure's message alone" is_equal "$(cat "$work/err")" \
    "Error: The run would end before the agent starts: failed: The working folder $(resolved "$work")/gone does not exist. Create it, or choose another one with jugi edit --cwd."

# A command job runs a shell command in place of an agent, and everything the command prints goes to output.log in the
# order written. jugi run, jugi show, jugi list, jugi logs, and jugi run --dry-run print the command and what it printed.
# The options that only an agent takes are refused, a prompt is refused for --command, and a job keeps its kind.
command_text="echo 'Reading the costs.'; echo 'warning: one account answered slowly' >&2; echo 'Posted the cost report.'"
check "jugi add --command exits 0" quiet "$jugi" add command-job --hourly --cwd "$work/cwd" --command "$command_text"
"$jugi" run command-job >"$work/command-run.out" 2>>"$work/output.log"
code=$?
check "jugi run of a command that exits 0 exits 0" is_equal "$code" 0
check "its Running line names /bin/sh" grep -q "^Running command-job with /bin/sh as run " "$work/command-run.out"
check "and its outcome is the last line that the command printed" \
    has "$work/command-run.out" ": Posted the cost report. See what it did with jugi logs command-job."
run=$(sed -n 's/^Running command-job with \/bin\/sh as run \(.*\)\.$/\1/p' "$work/command-run.out")
"$jugi" logs command-job >"$work/command-logs.out" 2>>"$work/output.log"
check "jugi logs of a command job prints what it printed, its error output in place" is_equal "$(sed 1,2d "$work/command-logs.out")" \
    "$(printf 'Reading the costs.\nwarning: one account answered slowly\nPosted the cost report.')"
"$jugi" logs command-job --raw >"$work/raw.out" 2>>"$work/output.log"
check "jugi logs --raw of a command job prints output.log byte for byte" cmp -s "$work/raw.out" "$JUGI_HOME/runs/command-job/$run/output.log"
"$jugi" logs command-job --stderr >/dev/null 2>"$work/err"
code=$?
check "jugi logs --stderr of a command job exits 1" is_equal "$code" 1
check "and says where the error output went" has "$work/err" \
    "Error: A command's error output goes to output.log with the rest of what it prints, in the order written. See it with jugi logs command-job $run."
"$jugi" show command-job >"$work/command-show.out" 2>>"$work/output.log"
check "jugi show of a command job prints its command under Command" grep -qx "Command:" "$work/command-show.out"
check "and the command itself" grep -qxF "  $command_text" "$work/command-show.out"
check "and no prompt and no setting of an agent" \
    sh -c '! grep -qE "^(Prompt:|Model |Effort |Permission |Extra args )" "$1"' sh "$work/command-show.out"
"$jugi" list --json >"$work/list.json" 2>>"$work/output.log"
check "jugi list --json gives the job command as its agent" is_equal "$(job_field "$work/list.json" command-job agent)" command
"$jugi" list >"$work/list.out" 2>>"$work/output.log"
check "jugi list shows command where it shows the agent" grep -qE "^command-job .* command$" "$work/list.out"
"$jugi" run command-job --dry-run >"$work/dry.out" 2>>"$work/output.log"
check "jugi run --dry-run of a command job prints the command that /bin/sh runs" grep -q "^/bin/sh -c " "$work/dry.out"
check "and that nothing goes on standard input" has "$work/dry.out" "Nothing goes on standard input. The environment comes from "
"$jugi" stats command-job >"$work/stats.out" 2>>"$work/output.log"
check "jugi stats of a command job counts its run" grep -qE "^Runs +1: 1 succeeded" "$work/stats.out"
check "and says that a command reports no tokens" grep -qE "^Tokens +none: a command reports no tokens$" "$work/stats.out"
check "and no cost" grep -qE "^Cost +none: a command reports no cost$" "$work/stats.out"
"$jugi" open command-job --print >/dev/null 2>"$work/err"
check "jugi open of a command job says that it has no conversation" has "$work/err" \
    "Error: command-job runs a command, which has no conversation to continue. See what it printed with jugi logs command-job."

quiet "$jugi" add failing-command --hourly --cwd "$work/cwd" \
    --command "echo 'Reading the costs.'; echo 'aws: the SSO session has expired' >&2; exit 3"
"$jugi" run failing-command >"$work/command-run.out" 2>>"$work/output.log"
code=$?
check "jugi run of a command that exits 3 exits 1" is_equal "$code" 1
check "its outcome names the code" has "$work/command-run.out" "Failed with exit code 3 in "
check "and gives the last lines, then the command that prints the rest" has "$work/command-run.out" \
    ": Reading the costs. / aws: the SSO session has expired. See what it printed with jugi logs failing-command "

quiet "$jugi" add blocked-command --hourly --cwd "$work/cwd" --command "touch '$work/cwd/ran'" \
    --precheck "echo 'The AWS login has expired.' >&2; exit 1"
"$jugi" run blocked-command >"$work/command-run.out" 2>>"$work/output.log"
code=$?
check "jugi run of a command job whose precheck fails exits 2" is_equal "$code" 2
check "and says what the precheck printed" has "$work/command-run.out" \
    "(precheck): The AWS login has expired. Fix that, then run jugi run blocked-command."
check "and the command did not run" test ! -e "$work/cwd/ran"
"$jugi" list --json >"$work/list.json" 2>>"$work/output.log"
check "and the job needs attention" is_equal "$(job_field "$work/list.json" blocked-command status.kind)" needsAttention
"$jugi" logs blocked-command >"$work/command-logs.out" 2>>"$work/output.log"
check "jugi logs of that run says that the command did not start" has "$work/command-logs.out" "The command did not start in this run."
check "and shows what the precheck printed" has "$work/command-logs.out" "The AWS login has expired."

"$jugi" add refused --hourly --cwd "$work/cwd" --command true --prompt "Say hello." --model haiku >/dev/null 2>"$work/err"
code=$?
check "jugi add --command with a prompt and a model exits 1" is_equal "$code" 1
check "and names both" has "$work/err" "Error: --command makes a command job, which runs no agent, so it takes no --prompt or --model."
"$jugi" add refused --hourly --cwd "$work/cwd" --agent command --prompt "Say hello." >/dev/null 2>"$work/err"
code=$?
check "jugi add --agent command exits 1" is_equal "$code" 1
check "and points at --command" has "$work/err" \
    "Error: --agent takes claude or codex. To run a shell command instead of an agent, give it with --command."
"$jugi" list >"$work/list.out" 2>>"$work/output.log"
check "and neither adds a job" lacks "$work/list.out" "refused"
"$jugi" edit command-job --prompt "Say hello." >/dev/null 2>"$work/err"
check "jugi edit --prompt of a command job points at --command" has "$work/err" \
    "Error: command-job runs a command, which has no prompt. Change the command with --command."
"$jugi" edit command-job --effort low --clear-extra-args >/dev/null 2>"$work/err"
check "jugi edit of a command job refuses the options of an agent" has "$work/err" \
    "Error: command-job runs a command and no agent, so it takes no --effort or --clear-extra-args."
"$jugi" edit done-job --command true >/dev/null 2>"$work/err"
check "jugi edit --command of an agent job says that a job keeps its kind" has "$work/err" \
    "Error: done-job runs claude, and a job keeps its kind, so it takes no --command. To run a command, remove it with jugi rm done-job and add it again with jugi add --command."
"$jugi" show done-job --json >"$work/show.json" 2>>"$work/output.log"
check "and the agent job keeps its prompt" is_equal "$(field "$work/show.json" prompt)" "Write the digest."
check "jugi edit --command of a command job exits 0" quiet "$jugi" edit command-job --command "echo 'Posted the new report.'"
"$jugi" show command-job --json >"$work/show.json" 2>>"$work/output.log"
check "and replaces its command" is_equal "$(field "$work/show.json" prompt)" "echo 'Posted the new report.'"

# jugi doctor checks the environment for a command job and no login, in a home of its own with only that job.
command_home="$work/doctor-command-home"
quiet env JUGI_HOME="$command_home" "$jugi" add command-job --hourly --cwd "$work/cwd" --command true
JUGI_HOME="$command_home" "$jugi" doctor >"$work/doctor.out" 2>&1
check "jugi doctor gives a command job a dry run without a login check" has "$work/doctor.out" \
    "command-job: would start /bin/sh. A command job has no login to check."
check "and checks the environment for it" grep -qE "^ok +environment +Runs read the environment of your login shell" "$work/doctor.out"

# Codex refuses to start when its sandbox mode is set twice, so jugi add and jugi edit refuse such a job, name both
# settings, and say which to keep.
twice="The job would set Codex's sandbox twice, with --permission read-only and with -s workspace-write in its extra arguments, and Codex refuses to start like that. Keep --permission and leave -s workspace-write out of the extra arguments, or clear --permission with --permission '' and keep -s workspace-write."
"$jugi" add twice --hourly --cwd "$work/cwd" --prompt "Sync." --agent codex --permission read-only \
    --extra-arg=-s --extra-arg=workspace-write >/dev/null 2>"$work/err"
code=$?
check "jugi add of a Codex job that sets its sandbox mode twice exits 1" is_equal "$code" 1
check "its error names both settings and says which to keep" has "$work/err" "Error: $twice"
"$jugi" list >"$work/list.out" 2>>"$work/output.log"
check "and it adds no job" lacks "$work/list.out" "twice"
quiet "$jugi" add sandboxed --hourly --cwd "$work/cwd" --prompt "Sync." --agent codex --extra-arg=-s --extra-arg=read-only
"$jugi" edit sandboxed --permission workspace-write >/dev/null 2>"$work/err"
code=$?
check "jugi edit that would set the sandbox mode a second time exits 1" is_equal "$code" 1
check "its error names the mode in the extra arguments" has "$work/err" "with --permission workspace-write and with -s read-only in its extra arguments"
"$jugi" show sandboxed --json >"$work/show.json" 2>>"$work/output.log"
check "and the job keeps its settings" is_equal "$(field "$work/show.json" job.permission)|$(field "$work/show.json" job.extraArgs.1)" "|read-only"
check "jugi edit that replaces the mode in the extra arguments succeeds" \
    quiet "$jugi" edit sandboxed --extra-arg=-s --extra-arg=workspace-write
"$jugi" show sandboxed --json >"$work/show.json" 2>>"$work/output.log"
check "and the job has that mode once" is_equal "$(field "$work/show.json" job.extraArgs.1)|$(field "$work/show.json" job.extraArgs.2)" "workspace-write|"

# A person pastes the steps of a Codex sandbox block into a shell as jugi prints them, and each keeps the job's other
# extra arguments as they are: an empty argument stays empty, and an argument that holds a character that jugi does
# not print gets no command, only words. A fake Codex reports the block.
cat >"$work/bin/codex" <<'EOF'
#!/bin/sh
if [ "$1" = login ]; then echo "Logged in using an API key" >&2; exit 0; fi
cat >/dev/null
echo '{"type":"thread.started","thread_id":"t"}'
echo '{"type":"item.completed","item":{"type":"agent_message","text":"{\"outcome\":\"blocked\",\"blocked_reason\":\"permission\",\"blocked_on\":\"Codex sandbox\",\"summary\":\"The sandbox denied a write.\"}"}}'
EOF
chmod +x "$work/bin/codex"
mkdir -p "$work/paste"
printf '#!/bin/sh\nexec "%s" "$@"\n' "$jugi" >"$work/paste/jugi"
chmod +x "$work/paste/jugi"

# Prints each jugi edit command that the text in file $1 tells a person to run, one per line, up to the full stop that
# ends its sentence. A command with a placeholder is left out.
commands_in() {
    python3 - "$1" <<'EOF'
import sys
text = open(sys.argv[1], encoding="utf-8").read()
start = 0
while (at := text.find("run jugi edit ", start)) >= 0:
    end, quoted = at + 4, False
    while end < len(text) and (quoted or text[end] != "." or text[end + 1:end + 2] not in (" ", "\n", "")):
        quoted = quoted != (text[end] == "'")
        end += 1
    if "<" not in text[at + 4:end]:
        print(text[at + 4:end])
    start = end
EOF
}

extra_args() {
    "$jugi" show "$1" --json >"$work/show.json" 2>>"$work/output.log"
    plutil -extract job.extraArgs json -o - "$work/show.json"
}

network='"-c","sandbox_workspace_write.network_access=true"]'
for shell in "sh" "bash --norc --noprofile -i" "zsh -f -i"; do
    shell_name=$(echo "$shell" | cut -d " " -f 1)
    quiet "$jugi" add "empty-$shell_name" --agent codex --hourly --cwd "$work/cwd" --prompt "Sync." --env "PATH=$work/bin:/usr/bin:/bin" \
        --extra-arg=--ignore-rules --extra-arg '' --extra-arg=-s --extra-arg=read-only
    "$jugi" run "empty-$shell_name" >"$work/paste.out" 2>>"$work/output.log"
    # shellcheck disable=SC2086
    commands_in "$work/paste.out" | PATH="$work/paste:/usr/bin:/bin" /bin/$shell >>"$work/output.log" 2>&1
    check "pasting the steps of a block into $shell_name keeps an empty extra argument" \
        is_equal "$(extra_args "empty-$shell_name")" '["--ignore-rules","","-s","workspace-write",'"$network"

    quiet "$jugi" add "unprinted-$shell_name" --agent codex --hourly --cwd "$work/cwd" --prompt "Sync." --env "PATH=$work/bin:/usr/bin:/bin" \
        --extra-arg=-c --extra-arg="developer_instructions='${esc}[31mred${esc}[0m'" --extra-arg=-s --extra-arg=read-only
    before=$(extra_args "unprinted-$shell_name")
    "$jugi" run "unprinted-$shell_name" >"$work/paste.out" 2>>"$work/output.log"
    # shellcheck disable=SC2086
    commands_in "$work/paste.out" | PATH="$work/paste:/usr/bin:/bin" /bin/$shell >>"$work/output.log" 2>&1
    check "and the steps of a block whose extra argument holds an escape character keep it in $shell_name" \
        is_equal "$(extra_args "unprinted-$shell_name")" "${before%]},$network"
done
check "the first step of that block says in words what to change" has "$work/paste.out" \
    "so first change that to -s workspace-write, giving every argument again with jugi edit unprinted-zsh --extra-arg. jugi prints no command for this, because an argument holds a character that it does not print."
check "and the text names no command that replaces the extra arguments" lacks "$work/paste.out" " --extra-arg="
check "and holds no escape character" lacks "$work/paste.out" "$esc"

# A person pastes each rm, chmod, mv, jugi pause, and jugi resume that jugi prints for a home whose path holds a space,
# a single quote, a $, or Korean letters into sh, bash, and zsh, and each shell passes every word as it is. Stand-ins
# for these programs write the arguments that they get instead of running.
mkdir -p "$work/stand-in"
for program in rm chmod mv jugi; do
    printf '#!/bin/sh\nprintf "[%%s]" "$@" >"%s/stand-in.args"\n' "$work" >"$work/stand-in/$program"
    chmod +x "$work/stand-in/$program"
done

# Prints the command in file $1 that follows $2, up to the first $3 outside single quotes. A $3 of . is the full stop
# that ends a sentence.
command_in() {
    python3 - "$@" <<'EOF'
import sys
text, start, end = open(sys.argv[1], encoding="utf-8").read(), sys.argv[2], sys.argv[3]
at = text.find(start)
if at < 0:
    sys.exit(1)
stop, quoted = at + len(start), False
while stop < len(text):
    if not quoted:
        if text[stop] == "." and text[stop + 1:stop + 2] in (" ", "\n", "") if end == "." else text.startswith(end, stop):
            break
        # A backslash outside quotes takes the character after it as it is, as in 'it'\''s'.
        if text[stop] == "\\":
            stop += 2
            continue
    quoted = quoted != (text[stop] == "'")
    stop += 1
print(text[at + len(start):stop])
EOF
}

# Pastes the command that command_in finds into each shell, and prints the arguments that each stand-in got, such as
# "sh: [a][b]" for a and b. Letters are composed, as in the paths that this script writes: jugi names a folder that it
# created as the file system gives it, with Korean letters decomposed, and APFS takes either form for the same name.
pasted() {
    command=$(command_in "$@") || return 1
    for shell in "sh" "bash --norc --noprofile -i" "zsh -f -i"; do
        rm -f "$work/stand-in.args"
        # shellcheck disable=SC2086
        printf '%s\n' "$command" | PATH="$work/stand-in:/usr/bin:/bin" /bin/$shell >>"$work/output.log" 2>&1
        printf '%s: %s\n' "${shell%% *}" "$(cat "$work/stand-in.args" 2>/dev/null)"
    done | python3 -c 'import sys, unicodedata; print(unicodedata.normalize("NFC", sys.stdin.read()), end="")'
}

# What pasted prints when each shell passes the arguments $1, written as pasted writes them.
in_each_shell() {
    printf 'sh: %s\nbash: %s\nzsh: %s\n' "$1" "$1" "$1"
}

physical_work=$(cd "$work" && pwd -P)
for parent in "My Jugi" "it's" '$HOME' "주기"; do
    awkward="$work/awkward/$parent/home"
    # The folder that the links below lead to, and the name that jugi gives it, with every link on the way followed.
    elsewhere="$work/awkward/$parent/elsewhere"
    named="$physical_work/awkward/$parent/elsewhere"
    quiet env JUGI_HOME="$awkward" "$jugi" add pasted --hourly --cwd "$work/cwd" --prompt "Say hello." --env "PATH=$work/bin:/usr/bin:/bin"
    quiet env JUGI_HOME="$awkward" "$jugi" run pasted
    mv "$awkward/runs/pasted" "$elsewhere"
    ln -s "$elsewhere" "$awkward/runs/pasted"
    JUGI_HOME="$awkward" "$jugi" rm pasted >/dev/null 2>"$work/err"
    check "the jugi pause that jugi rm gives for a link at the runs folder of a job in $parent passes the id as it is" \
        is_equal "$(pasted "$work/err" "Run " " first")" "$(in_each_shell "[pause][pasted]")"
    check "and the rm that it gives passes the link's path as it is" \
        is_equal "$(pasted "$work/err" "delete the link with " .)" "$(in_each_shell "[$awkward/runs/pasted]")"
    JUGI_HOME="$awkward" "$jugi" run pasted >/dev/null 2>"$work/run.err"
    JUGI_HOME="$awkward" "$jugi" doctor 2>&1 | grep "No run of pasted" >"$work/doctor.out"
    for command in run doctor; do
        if [ "$command" = run ]; then text="$work/run.err" resumed=", and run"; else text="$work/doctor.out" resumed=.; fi
        check "the jugi pause that jugi $command gives for a link at the runs folder of a job in $parent passes the id as it is" \
            is_equal "$(pasted "$text" "Run " " first")" "$(in_each_shell "[pause][pasted]")"
        check "and the rm passes the link's path as it is" \
            is_equal "$(pasted "$text" "delete the link with " .)" "$(in_each_shell "[$awkward/runs/pasted]")"
        check "and the mv passes the folder that the link leads to and the link's path as they are" \
            is_equal "$(pasted "$text" "in its place with " .)" "$(in_each_shell "[$named][$awkward/runs/pasted]")"
        check "and the jugi resume passes the id as it is" \
            is_equal "$(pasted "$text" "Then run " "$resumed")" "$(in_each_shell "[resume][pasted]")"
    done
    rm "$awkward/runs/pasted"
    mv "$elsewhere" "$awkward/runs/pasted"

    mv "$awkward/runs" "$elsewhere"
    ln -s "$elsewhere" "$awkward/runs"
    JUGI_HOME="$awkward" "$jugi" rm pasted >/dev/null 2>"$work/err"
    check "the rm -r that jugi rm gives for a link at runs/ in $parent passes the job's folders as they are" \
        is_equal "$(pasted "$work/err" "such as with " .)" "$(in_each_shell "[-r][$awkward/jobs/pasted][$awkward/runs/pasted]")"
    JUGI_HOME="$awkward" "$jugi" run pasted >/dev/null 2>"$work/err"
    check "the mv that jugi run gives for a link at runs/ in $parent passes the folder that it leads to and the link as they are" \
        is_equal "$(pasted "$work/err" "in its place with " .)" "$(in_each_shell "[$named][$awkward/runs]")"
    rm "$awkward/runs"
    mv "$elsewhere" "$awkward/runs"

    rm "$awkward/runs/pasted/.lock"
    ln -s "$work/awkward/lock-elsewhere" "$awkward/runs/pasted/.lock"
    JUGI_HOME="$awkward" "$jugi" run pasted >/dev/null 2>"$work/err"
    check "jugi run of a job in $parent whose lock file is a link that leads nowhere creates nothing behind the link" \
        test ! -e "$work/awkward/lock-elsewhere"
    check "and the rm that it gives for that link passes the link's path as it is" \
        is_equal "$(pasted "$work/err" "Delete the link with " ", then run")" "$(in_each_shell "[$awkward/runs/pasted/.lock]")"
    rm "$awkward/runs/pasted/.lock"

    chmod 000 "$awkward/jobs"
    JUGI_HOME="$awkward" "$jugi" doctor >"$work/doctor.out" 2>&1
    chmod 700 "$awkward/jobs"
    check "the chmod that jugi doctor gives for a jobs folder in $parent that cannot be listed passes the folder as it is" \
        is_equal "$(pasted "$work/doctor.out" "such as with " .)" "$(in_each_shell "[u+rwx][$awkward/jobs]")"

    chmod 500 "$awkward/runs/pasted"
    JUGI_HOME="$awkward" "$jugi" doctor >"$work/doctor.out" 2>&1
    chmod 700 "$awkward/runs/pasted"
    check "the chmod that jugi doctor gives for a runs folder in $parent that cannot be written passes the folder as it is" \
        is_equal "$(pasted "$work/doctor.out" "Fix it with " .)" "$(in_each_shell "[u+rwx][$awkward/runs/pasted]")"

    # on stops at the lock, before it calls launchctl.
    mkdir -p "$awkward/scheduler"
    chmod 500 "$awkward/scheduler"
    JUGI_HOME="$awkward" CFFIXED_USER_HOME="$work/user" "$jugi" scheduler on --program "$jugi" >/dev/null 2>"$work/err"
    chmod 700 "$awkward/scheduler"
    check "the chmod that jugi scheduler on gives for a scheduler folder in $parent that cannot be written passes it as it is" \
        is_equal "$(pasted "$work/err" "such as with " ", then run")" "$(in_each_shell "[u+rwx][$awkward/scheduler]")"
done

# A -c value of 30,000 arrays inside one another, which Codex reads as its text: jugi add, jugi edit, and jugi run read
# it, and none of them stops on it.
deep="x=$(python3 -c 'print("[" * 30000 + "]" * 30000)')"
check "jugi add of a Codex job with a value of 30,000 arrays inside one another succeeds" \
    quiet "$jugi" add deep --agent codex --hourly --cwd "$work/cwd" --prompt "Sync." --env "PATH=$work/bin:/usr/bin:/bin" \
    --extra-arg=-s --extra-arg=workspace-write --extra-arg=-c --extra-arg="$deep"
check "and jugi edit of it succeeds" quiet "$jugi" edit deep --add-extra-arg=-c --add-extra-arg="$deep"
"$jugi" run deep >"$work/deep.out" 2>>"$work/output.log"
check "and jugi run of it prints the block" has "$work/deep.out" \
    "The job already has workspace-write. For the network, run jugi edit deep --add-extra-arg=-c --add-extra-arg=sandbox_workspace_write.network_access=true."

# The scheduler commands in homes of their own, which hold no job, so no tick here starts a run.
tick_home="$work/tick-home"
mkdir -p "$tick_home"
printf 'not a folder\n' >"$tick_home/scheduler"
: >"$work/read-only"
# Standard error opened only to read fails every write, as tick.log does on a full disk.
JUGI_HOME="$tick_home" "$jugi" tick >/dev/null 2<"$work/read-only"
code=$?
check "a tick that can write neither the heartbeat nor standard error exits 1 instead of crashing" is_equal "$code" 1

lock_home="$work/lock-home"
mkdir -p "$lock_home/scheduler"
rm -f "$work/locked"
python3 - "$lock_home/scheduler/.lock" "$work/locked" <<'EOF' &
import fcntl, os, sys, time
descriptor = os.open(sys.argv[1], os.O_RDWR | os.O_CREAT, 0o600)
fcntl.flock(descriptor, fcntl.LOCK_EX)
open(sys.argv[2], "w").close()
time.sleep(1)
EOF
holder=$!
i=0
while [ ! -e "$work/locked" ] && [ "$i" -lt 100 ]; do
    sleep 0.1
    i=$((i + 1))
done
JUGI_HOME="$lock_home" "$jugi" scheduler off >/dev/null 2>"$work/err"
wait "$holder"
check "jugi scheduler off that finds the lock of its home held says on standard error that it waits" has "$work/err" \
    "Waiting up to 40 seconds for another jugi scheduler on or off of this home to end."

doctor_home="$work/doctor-home"
mkdir -p "$doctor_home/jobs"
chmod 000 "$doctor_home/jobs"
JUGI_HOME="$doctor_home" "$jugi" doctor >"$work/doctor.out" 2>&1
chmod 700 "$doctor_home/jobs"
check "jugi doctor gives a jobs folder that cannot be listed its fix, then says to run it again" has "$work/doctor.out" \
    "Make $doctor_home/jobs a folder that you can read, such as with chmod u+rwx $doctor_home/jobs. Then run jugi doctor again."

# Runs jugi with the user home $work/user, whose LaunchAgents folder holds the entry files of this script's homes.
in_user_home() {
    CFFIXED_USER_HOME="$work/user" "$jugi" "$@"
}

# On a disk mounted read-only, neither chmod nor deleting .lock works, so on gives the system's words. It stops before
# it calls launchctl. jugi scheduler status and jugi doctor give the same words for the scheduler folder and for the
# folder where the runs of a paused job, which gets no dry run, would start. The home's entry file, which nothing
# loads, makes status and doctor look at the heartbeat.
ro_source="$work/read-only-source/home"
mkdir -p "$ro_source/scheduler/.lock"
quiet env JUGI_HOME="$ro_source" "$jugi" add stuck --hourly --cwd "$work/cwd" --prompt "Write the digest." \
    --env "PATH=$work/bin:/usr/bin:/bin"
quiet env JUGI_HOME="$ro_source" "$jugi" pause stuck
if attach "$work/read-only.dmg" "$work/read-only-disk" -srcfolder "$work/read-only-source" -fs HFS+ -format UDRO; then
    ro_home="$work/read-only-disk/home"
    JUGI_HOME="$ro_home" "$jugi" scheduler on >/dev/null 2>"$work/err"
    code=$?
    check "jugi scheduler on in a home on a disk mounted read-only exits 1" is_equal "$code" 1
    check "it gives the system's words instead of a fix that the disk refuses" has "$work/err" \
        "Error: jugi cannot lock $work/read-only-disk/home/scheduler/.lock: Read-only file system. jugi scheduler on and off of one home take turns through this lock, so this command left the launchd entry as it was. Fix that problem, then run jugi scheduler on again."
    JUGI_HOME="$ro_home" in_user_home scheduler status --json >"$work/ro.json" 2>>"$work/output.log"
    mkdir -p "$work/user/Library/LaunchAgents"
    python3 - "$(field "$work/ro.json" file)" "$(field "$work/ro.json" label)" "$jugi" "$ro_home" <<'EOF'
import plistlib, sys
file, label, program, home = sys.argv[1:]
with open(file, "wb") as entry:
    plistlib.dump({"Label": label, "ProgramArguments": [program, "tick"], "EnvironmentVariables": {"JUGI_HOME": home},
                   "StandardErrorPath": home + "/scheduler/tick.log"}, entry)
EOF
    unwritable="No tick can write the heartbeat in $ro_home/scheduler: Read-only file system."
    JUGI_HOME="$ro_home" in_user_home scheduler status >"$work/ro-status.out" 2>&1
    code=$?
    check "jugi scheduler status of that home exits 1" is_equal "$code" 1
    check "and gives the system's words for its scheduler folder, as on does" has "$work/ro-status.out" "$unwritable"
    check "and says to fix that problem instead of a fix that the disk refuses" has "$work/ro-status.out" \
        "Fix that problem with $ro_home/scheduler."
    check "and names no chmod" lacks "$work/ro-status.out" chmod
    JUGI_HOME="$ro_home" in_user_home doctor >"$work/ro-doctor.out" 2>&1
    code=$?
    check "jugi doctor of that home exits 1" is_equal "$code" 1
    check "and its scheduler line says what status says" has "$work/ro-doctor.out" "$unwritable"
    check "and its line for the paused job gives the system's words for the folder where its runs would start" \
        has "$work/ro-doctor.out" \
        "No run of stuck can start, because jugi cannot create its run folders in $ro_home: Read-only file system. Fix that problem. Then run jugi doctor again."
    check "and names no chmod" lacks "$work/ro-doctor.out" chmod
else
    check "a disk image mounted read-only can be attached" false
fi

# A tick that finds the disk full exits with 2, which jugi scheduler status reads from launchd, because tick.log on that
# disk can say nothing. APFS, the file system of every Mac's startup disk, still shows a few free megabytes then.
# A home on the startup disk whose scheduler folder links onto that disk gets the one launchd entry that this script
# loads. Its first tick runs before the disk fills, and a tick that launchd starts after that exits with 2.
if attach "$work/full.dmg" "$work/full-disk" -size 20m -fs APFS -volname jugi-full; then
    full_home="$work/full-disk/home"
    linked_home="$work/linked-home"
    mkdir -p "$full_home/scheduler" "$work/full-disk/heartbeat" "$linked_home"
    : >"$full_home/scheduler/tick.log"
    ln -s "$work/full-disk/heartbeat" "$linked_home/scheduler"
    JUGI_HOME="$linked_home" in_user_home scheduler status --json >"$work/linked.json" 2>>"$work/output.log"
    loaded=$(field "$work/linked.json" label)
    # The program lies at a path that a shell would split, and on names it as it is.
    program="$work/awkward/it's my \$HOME/jugi"
    mkdir -p "$(dirname "$program")"
    ln -s "$jugi" "$program"
    JUGI_HOME="$linked_home" in_user_home scheduler on --program "$program" >"$work/on.out" 2>>"$work/output.log"
    code=$?
    check "jugi scheduler on of a home whose scheduler folder links onto another disk exits 0" is_equal "$code" 0
    check "and it names the program that launchd runs as a shell reads it back" \
        is_equal "$(command_in "$work/on.out" "launchd runs " " every minute" | sed 's/^/print -rl -- /' | zsh -f)" "$(printf '%s\ntick' "$program")"
    dd if=/dev/zero of="$work/full-disk/filler" bs=65536 >/dev/null 2>&1
    dd if=/dev/zero of="$work/full-disk/more-filler" bs=512 >/dev/null 2>&1
    JUGI_HOME="$full_home" "$jugi" tick >/dev/null 2>>"$full_home/scheduler/tick.log"
    code=$?
    check "a tick on a full APFS disk, with standard error on that disk as launchd gives it, exits 2" is_equal "$code" 2
    quiet launchctl kickstart "gui/$(id -u)/$loaded"
    i=0
    while JUGI_HOME="$linked_home" in_user_home scheduler status --json >"$work/linked.json" 2>>"$work/output.log"
        [ "$(field "$work/linked.json" launchd.lastExitCode)" != 2 ] && [ "$i" -lt 60 ]; do
        sleep 0.5
        i=$((i + 1))
    done
    full_fix="Free space on the disk that holds $(resolved "$work/full-disk/heartbeat"), which is full."
    JUGI_HOME="$linked_home" in_user_home scheduler status >"$work/full-status.out" 2>&1
    code=$?
    check "jugi scheduler status of that home, after launchd started a tick on the full disk, exits 1" is_equal "$code" 1
    check "and says to free space on the disk that the link leads to, which holds the heartbeat" \
        has "$work/full-status.out" "The last tick exited with 2, because the disk is full. Fix: $full_fix"
    JUGI_HOME="$linked_home" in_user_home doctor >"$work/full-doctor.out" 2>&1
    code=$?
    check "jugi doctor of that home exits 1" is_equal "$code" 1
    check "and its scheduler line says what status says" has "$work/full-doctor.out" "$full_fix"
    JUGI_HOME="$linked_home" in_user_home scheduler off >>"$work/output.log" 2>&1
    code=$?
    launchctl print "gui/$(id -u)/$loaded" >/dev/null 2>&1 && code="$code, still loaded"
    [ -e "$work/user/Library/LaunchAgents/$loaded.plist" ] && code="$code, entry file left"
    check "jugi scheduler off of that home exits 0 and leaves no entry loaded and no entry file" is_equal "$code" 0
    [ "$code" = 0 ] && loaded=""
else
    check "a disk image of APFS can be attached" false
fi

for command in "list" "runs blocked-job" "runs done-job" "show blocked-job"; do
    echo "--- jugi $command"
    # shellcheck disable=SC2086
    "$jugi" $command 2>&1
done

if [ "$failures" -gt 0 ]; then
    echo "$failures check(s) failed. Output of the jugi commands:"
    cat "$work/output.log"
    exit 1
fi
echo "All checks passed."
