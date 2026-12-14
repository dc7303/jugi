#!/bin/sh
# Live checks for jugi stats and the tokens of run.json. Fake agents stand in for Claude Code and Codex. Runs against a
# fresh temporary home, with a user home of its own in CFFIXED_USER_HOME, so it never changes ~/.jugi or
# ~/Library/LaunchAgents. Set JUGI to a jugi binary to check that binary instead of a release build of this checkout.
#
# Usage: p8-stats.sh [real | perf]. With real, it runs instead one job of the real Claude Code, with model haiku and
# effort low, and one of the real Codex, each once, and checks the tokens that run.json records against the agent's
# events. The agents keep their own records of these runs in their session stores. Set KEEP to a folder to copy the two
# events.jsonl files there. With perf, it times jugi stats instead over the 43,200 runs that a job that runs every
# minute keeps at the default History of 30 days, which take about 506 MiB of disk while it runs, and fails when the
# median of five runs of a command exceeds 5 seconds.
set -u

root=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d)
holder=""
sealed=""
trap '[ -z "$holder" ] || kill "$holder" 2>/dev/null; [ -z "$sealed" ] || chmod 700 "$sealed"; rm -rf "$work"' EXIT
trap 'exit 130' INT TERM HUP
export JUGI_HOME="$work/home" CFFIXED_USER_HOME="$work/user"
mkdir -p "$work/bin" "$work/cwd" "$work/user"
failures=0
minute=$(date -u -v0S +%s)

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

# Prints nothing when the value is missing or null.
field() {
    plutil -extract "$2" raw -o - "$1" 2>/dev/null
}

# Usage: job_field <output of jugi stats --json> <job> <key>
job_field() {
    i=0
    while entry_id=$(field "$1" "$i.id"); do
        if [ "$entry_id" = "$2" ]; then
            field "$1" "$i.$3"
            return
        fi
        i=$((i + 1))
    done
}

# Usage: json_text <output of jugi stats --json> <job> <key>
# Prints a number as the JSON text writes it, which plutil would round to six places.
json_text() {
    python3 -c 'import json, sys; print(next(j for j in json.load(open(sys.argv[1]), parse_float=str) if j["id"] == sys.argv[2])[sys.argv[3]])' "$@"
}

row_is() {
    python3 - "$@" <<'EOF'
import re, sys
path, job, *cells = sys.argv[1:]
for line in open(path, encoding="utf-8"):
    found = re.split(r" {2,}", line.rstrip("\n"))
    if found[0] == job:
        if len(found) - 1 == len(cells) and all(c in ("*", f) for c, f in zip(cells, found[1:])):
            sys.exit(0)
        print(f"the row of {job} is {found[1:]}", file=sys.stderr)
        sys.exit(1)
print(f"no row of {job}", file=sys.stderr)
sys.exit(1)
EOF
}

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
limits = dict(pair.split("=") for pair in sys.argv[2:])
line_limit = int(limits.pop("line", sys.maxsize))
limits = {int(column): int(limit) for column, limit in limits.items()}
rows = [cells(line) for line in lines]
problems = [f"line {n + 1} is not lined up with line 1: {lines[n]}" for n, row in enumerate(rows)
            if [start for start, _ in row] != [start for start, _ in rows[0]]]
problems += [f"line {n + 1}, column {column} takes {row[column][1]} columns, more than {limit}"
             for n, row in enumerate(rows) for column, limit in limits.items() if row[column][1] > limit]
problems += [f"line {n + 1} takes {sum(map(columns, line))} columns, more than {line_limit}"
             for n, line in enumerate(lines) if sum(map(columns, line)) > line_limit]
print("\n".join(problems), file=sys.stderr)
sys.exit(1 if problems or not lines else 0)
EOF
}

du_kib() {
    du -sck "$@" | tail -1 | cut -f1
}

# Usage: time_at <hours ago> <seconds after> <date format>
time_at() {
    date -u -r $((minute - $1 * 3600 + $2)) +"$3"
}

# Usage: write_record <job> <hours ago> <seconds taken> <outcome> <cost> [<tokens>]
# Writes the run.json of a run whose agent never started, and prints its id. Without tokens, the file is one from
# before jugi recorded them.
write_record() {
    record_job=$1 record_hours=$2 record_seconds=$3 record_outcome=$4 record_cost=$5
    record_id=$(time_at "$record_hours" 0 %Y%m%dT%H%M%SZ)-s
    record_tokens=""
    [ $# -lt 6 ] || record_tokens=",
  \"tokens\": $6"
    mkdir -p "$JUGI_HOME/runs/$record_job/$record_id"
    printf '{\n  "schemaVersion": 1,\n  "id": "%s",\n  "jobId": "%s",\n  "trigger": "scheduled",\n  "scheduledFor": "%s",\n  "startedAt": "%s",\n  "endedAt": "%s",\n  "pid": 4242,\n  "outcome": %s,\n  "agent": "claude",\n  "model": null,\n  "effort": null,\n  "sessionId": "s",\n  "costUSD": %s%s\n}\n' \
        "$record_id" "$record_job" "$(time_at "$record_hours" 0 %Y-%m-%dT%H:%M:%SZ)" "$(time_at "$record_hours" 0 %Y-%m-%dT%H:%M:%SZ)" \
        "$(time_at "$record_hours" "$record_seconds" %Y-%m-%dT%H:%M:%SZ)" "$record_outcome" "$record_cost" "$record_tokens" \
        >"$JUGI_HOME/runs/$record_job/$record_id/run.json"
    echo "$record_id"
}

# Usage: write_run <job> <hours ago> <seconds taken> <outcome> <cost> [<tokens>]
# As write_record, for a run whose agent started.
write_run() {
    run_id=$(write_record "$@")
    echo '{}' >"$JUGI_HOME/runs/$1/$run_id/command.json"
    echo '{"type":"result"}' >"$JUGI_HOME/runs/$1/$run_id/events.jsonl"
    echo "$run_id"
}

# Usage: show <arguments of jugi stats>
show() {
    echo "--- jugi stats $*"
    "$jugi" stats "$@" 2>&1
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

if [ "${1:-}" = perf ]; then
    quiet "$jugi" add every-minute --cron "* * * * *" --cwd "$work/cwd" --prompt "Report."
    python3 - "$JUGI_HOME/runs/every-minute" <<'EOF'
import datetime, os, sys
folder = sys.argv[1]
now = datetime.datetime.now(datetime.timezone.utc).replace(second=0, microsecond=0)
for minute in range(43_200):
    start = now - datetime.timedelta(minutes=43_200 - minute)
    id = start.strftime("%Y%m%dT%H%M%SZ") + "-s"
    time = start.strftime("%Y-%m-%dT%H:%M:%SZ")
    end = (start + datetime.timedelta(seconds=40 + minute % 20)).strftime("%Y-%m-%dT%H:%M:%SZ")
    run = os.path.join(folder, id)
    os.makedirs(run)
    with open(os.path.join(run, "run.json"), "w") as f:
        f.write(f'{{"schemaVersion": 1, "id": "{id}", "jobId": "every-minute", "trigger": "scheduled", "scheduledFor": "{time}", '
                f'"startedAt": "{time}", "endedAt": "{end}", "pid": 4242, "outcome": {{"kind": "succeeded", "summary": "Posted the report."}}, '
                f'"agent": "claude", "model": null, "effort": null, "sessionId": "s", "costUSD": 0.0{minute % 9 + 1}, '
                f'"tokens": {{"input": {minute % 50}, "cacheRead": 61022, "cacheWrite": 9841, "output": 734, "reasoning": 81}}}}\n')
    for name, text in (("command.json", "{}\n"), ("events.jsonl", '{"type":"result"}\n'), ("stderr.log", "")):
        with open(os.path.join(run, name), "w") as f:
            f.write(text)
EOF
    echo "Home: 1 job, $(find "$JUGI_HOME/runs/every-minute" -name run.json | wc -l | tr -d ' ') runs, $(du_kib "$JUGI_HOME/runs") KiB."
    echo "Machine: $(sysctl -n hw.ncpu) cores."
    time_stats() {
        python3 - "$jugi" stats "$@" <<'EOF'
import os, statistics, subprocess, sys, time
times = []
subprocess.run(sys.argv[1:], stdout=subprocess.DEVNULL, check=True)
for _ in range(5):
    start = time.monotonic()
    subprocess.run(sys.argv[1:], stdout=subprocess.DEVNULL, check=True)
    times.append(time.monotonic() - start)
median = statistics.median(times)
load = " ".join(f"{value:.1f}" for value in os.getloadavg())
print(f"{'PASS' if median <= 5 else 'FAIL'} jugi {' '.join(sys.argv[2:])}: median {median:.2f} s of 5 runs, "
      f"{min(times):.2f} to {max(times):.2f} s, load averages {load}")
sys.exit(0 if median <= 5 else 1)
EOF
    }
    time_stats || failures=$((failures + 1))
    time_stats every-minute || failures=$((failures + 1))
    time_stats --json || failures=$((failures + 1))
    time_stats --days 1 || failures=$((failures + 1))
    [ "$failures" = 0 ] || exit 1
    exit 0
fi

if [ "${1:-}" = real ]; then
    mkdir -p "$work/real"
    tokens_match() {
        python3 - "$@" <<'EOF'
import json, sys
events = [json.loads(line) for line in open(sys.argv[1]) if line.startswith("{")]
recorded = json.load(open(sys.argv[2]))["tokens"]
if sys.argv[3] == "claude":
    models = [e for e in events if e.get("type") == "result"][-1]["modelUsage"].values()
    expected = {
        "input": sum(m["inputTokens"] for m in models), "cacheRead": sum(m["cacheReadInputTokens"] for m in models),
        "cacheWrite": sum(m["cacheCreationInputTokens"] for m in models), "output": sum(m["outputTokens"] for m in models),
        "reasoning": sum(m["thinkingTokens"] for m in models) if all("thinkingTokens" in m for m in models) else None,
    }
else:
    usage = [e for e in events if e.get("type") == "turn.completed"][-1]["usage"]
    cached, written = usage["cached_input_tokens"], usage.get("cache_write_input_tokens", 0)
    expected = {
        "input": max(0, usage["input_tokens"] - cached - written), "cacheRead": cached, "cacheWrite": written,
        "output": usage["output_tokens"], "reasoning": usage.get("reasoning_output_tokens"),
    }
print(f"recorded {recorded}, events {expected}")
sys.exit(0 if recorded == expected else 1)
EOF
    }
    model=${JUGI_LIVE_CODEX_MODEL:-gpt-6-luna}
    quiet "$jugi" add real-claude --hourly --model haiku --effort low --timeout-minutes 5 --cwd "$work/real" \
        --prompt "Reply with the single word ready."
    quiet "$jugi" add real-codex --agent codex --hourly --model "$model" --effort low --timeout-minutes 5 --cwd "$work/real" \
        --prompt "Reply with the single word ready."
    for job in real-claude real-codex; do
        agent=${job#real-}
        uptime | sed 's/.*load/load/'
        "$jugi" run "$job" --json >"$work/$job.json" 2>>"$work/output.log"
        check "$job: jugi run exits 0" is_equal $? 0
        folder="$JUGI_HOME/runs/$job/$(field "$work/$job.json" id)"
        check "$job: run.json records the tokens that the events report" tokens_match "$folder/events.jsonl" "$folder/run.json" "$agent"
        echo "$job: took $(field "$work/$job.json" startedAt) to $(field "$work/$job.json" endedAt), $(du_kib "$folder") KiB on disk:"
        ls -l "$folder" | awk 'NR > 1 { print "  " $5 " bytes  " $9 }'
        if [ -n "${KEEP:-}" ]; then cp "$folder/events.jsonl" "$KEEP/$job-events.jsonl"; fi
    done
    "$jugi" stats >"$work/stats.out" 2>>"$work/output.log"
    check "jugi stats exits 0" is_equal $? 0
    check "jugi stats shows tokens for both agents and no cost for Codex" \
        row_is "$work/stats.out" real-codex 1 "1 succeeded" "*" "*" "*" "*" none none "*"
    show
    show real-claude
    show real-codex
    if [ "$failures" -gt 0 ]; then
        echo "$failures check(s) failed. Output of the jugi commands:"
        sed "s|$HOME|~|g" "$work/output.log"
        exit 1
    fi
    echo "All checks passed."
    exit 0
fi

cat >"$work/bin/claude" <<'EOF'
#!/bin/sh
if [ "$1" = auth ]; then echo '{"loggedIn": true}'; exit 0; fi
cat >/dev/null
cat "$REPORT_FILE"
EOF
cat >"$work/bin/codex" <<'EOF'
#!/bin/sh
if [ "$1" = login ]; then echo "Logged in using an API key" >&2; exit 0; fi
cat >/dev/null
cat "$EVENTS_FILE"
EOF
chmod +x "$work/bin/claude" "$work/bin/codex"

# Usage: entry <input> <cache read> <cache write> <output>
entry() {
    printf '{"inputTokens":%s,"cacheReadInputTokens":%s,"cacheCreationInputTokens":%s,"outputTokens":%s,"webSearchRequests":0,"costUSD":0,"contextWindow":200000,"maxOutputTokens":32000}' "$1" "$2" "$3" "$4"
}

# Usage: claude_reports <cost> <modelUsage>
claude_reports() {
    printf '%s\n' "{\"type\":\"result\",\"is_error\":false,\"terminal_reason\":\"completed\",\"result\":\"done\",\"structured_output\":{\"outcome\":\"completed\",\"blocked_reason\":\"none\",\"blocked_on\":\"\",\"summary\":\"Wrote the digest.\"},\"session_id\":\"s\",\"total_cost_usd\":$1,\"usage\":{\"input_tokens\":1,\"cache_creation_input_tokens\":0,\"cache_read_input_tokens\":0,\"output_tokens\":1},\"modelUsage\":$2}" >"$work/claude.json"
}

# Usage: add_job <id> [<more options of jugi add>]
add_job() {
    quiet "$jugi" add "$@" --hourly --cwd "$work/cwd" --prompt Report. --env "PATH=$work/bin:/usr/bin:/bin"
}

report='{"type":"item.completed","item":{"type":"agent_message","text":"{\"outcome\":\"completed\",\"blocked_reason\":\"none\",\"blocked_on\":\"\",\"summary\":\"Wrote the digest.\"}"}}'

add_job claude-job --env "REPORT_FILE=$work/claude.json"
add_job codex-job --agent codex --env "EVENTS_FILE=$work/codex.jsonl"
add_job blocked-job --precheck "exit 3" --env "REPORT_FILE=$work/claude.json"
add_job empty-job
add_job running-job
add_job mixed-job

claude_reports 0.01 "{\"main-model\":$(entry 100 8000 1500 400)}"
quiet "$jugi" run claude-job
claude_reports 0.02 "{\"main-model\":$(entry 200 12000 2800 1000),\"helper-model\":$(entry 50 3000 500 450)}"
quiet "$jugi" run claude-job
claude_reports 0.10 "{\"main-model\":$(entry 300 80000 7700 2000)}"
quiet "$jugi" run claude-job
quiet write_run claude-job 48 180 '{"kind": "succeeded", "summary": "Wrote the digest."}' 0.06
old=$(write_run claude-job 240 600 '{"kind": "succeeded", "summary": "Wrote the digest."}' 0.40 \
    '{"input": 1070, "cacheRead": 449900, "cacheWrite": 40000, "output": 9030, "reasoning": null}')
quiet write_record claude-job 24 0 '{"kind": "skipped", "reason": "overlap"}' null null

printf '%s\n' '{"type":"thread.started","thread_id":"t"}' "$report" \
    '{"type":"turn.completed","usage":{"input_tokens":24763,"cached_input_tokens":24000,"cache_write_input_tokens":448,"output_tokens":122,"reasoning_output_tokens":64}}' \
    >"$work/codex.jsonl"
quiet "$jugi" run codex-job
printf '%s\n' '{"type":"thread.started","thread_id":"t"}' \
    '{"type":"turn.completed","usage":{"input_tokens":1000,"cached_input_tokens":800,"output_tokens":50,"reasoning_output_tokens":20}}' \
    "$report" \
    '{"type":"turn.completed","usage":{"input_tokens":2600,"cached_input_tokens":2000,"cache_write_input_tokens":100,"output_tokens":130,"reasoning_output_tokens":60}}' \
    >"$work/codex.jsonl"
quiet "$jugi" run codex-job

quiet "$jugi" run blocked-job
going=$(time_at 0 0 %Y%m%dT%H%M%SZ)-s
mkdir -p "$JUGI_HOME/runs/running-job/$going"
printf '{"schemaVersion": 1, "id": "%s", "jobId": "running-job", "trigger": "scheduled", "scheduledFor": "%s", "startedAt": "%s", "endedAt": null, "pid": 4242, "outcome": null, "agent": "claude", "model": null, "effort": null, "sessionId": null, "costUSD": null, "tokens": null}\n' \
    "$going" "$(time_at 0 0 %Y-%m-%dT%H:%M:%SZ)" "$(time_at 0 0 %Y-%m-%dT%H:%M:%SZ)" >"$JUGI_HOME/runs/running-job/$going/run.json"
quiet write_run mixed-job 5 60 '{"kind": "succeeded", "summary": "Wrote the digest."}' null null
quiet write_run mixed-job 4 60 '{"kind": "blocked", "reason": "authentication", "on": "GitHub CLI", "detail": "gh asked for gh auth login", "fix": null}' null null
quiet write_run mixed-job 3 60 '{"kind": "failed", "exitCode": 1, "message": "claude ended with exit code 1."}' null null
quiet write_run mixed-job 2 3600 '{"kind": "timedOut"}' null null
quiet write_record mixed-job 1 0 '{"kind": "skipped", "reason": "overlap"}' null null

"$jugi" stats >"$work/stats.out" 2>>"$work/output.log"
check "jugi stats exits 0" is_equal $? 0
head -n 7 "$work/stats.out" >"$work/stats-table.txt"
check "jugi stats: one line per job, lined up, OUTCOMES at most 30 columns, and each line at most 120" \
    table_ok "$work/stats-table.txt" 2=30 line=120
check "jugi stats: the Claude job counts tokens and cost over the runs that reported them, the median and the sum" \
    row_is "$work/stats.out" claude-job 6 "5 succeeded, 1 skipped" "*" "10m 0s" 55K 620K '$0.06' '$0.59' "$(du_kib "$JUGI_HOME/runs/claude-job") KiB"
check "jugi stats: OUTCOMES that do not fit are cut, and the note says where to read them" \
    sh -c 'grep -qF "1 succeeded, 1 blocked, 1 fai…" "$1" && grep -qF "A cell that ends in … is cut short. Run jugi stats <id> to read it in full." "$1"' - "$work/stats.out"
check "jugi stats: the Codex job counts the last completed turn of each run, and no cost" \
    row_is "$work/stats.out" codex-job 2 "2 succeeded" "*" "*" 13.8K 27.6K none none "*"
check "jugi stats: a run that a precheck blocked has no time and no tokens" \
    row_is "$work/stats.out" blocked-job 1 "1 blocked" - - none none none none "*"
check "jugi stats: a job without runs has none, not zero" row_is "$work/stats.out" empty-job 0 - - - none none none none "0 B"
check "jugi stats: a run without an ending while nothing holds the lock stopped without one" \
    row_is "$work/stats.out" running-job 1 "1 failed" - - none none none none "*"
check "jugi stats: says which runs it counts and what the medians are" \
    has "$work/stats.out" "TYPICAL, TOKENS/RUN, and COST/RUN are the median run's. Times count the runs whose agent started and that ended,"

"$jugi" stats --json >"$work/stats.json" 2>>"$work/output.log"
check "jugi stats --json exits 0" is_equal $? 0
check "jugi stats --json: the Claude job's tokens add up every model of each run and its runs" \
    is_equal "$(job_field "$work/stats.json" claude-job tokenTotal.total) $(job_field "$work/stats.json" claude-job tokens.typical)" "620000 55000"
check "jugi stats --json: the run from before tokens counts as unreported, and the skipped run not at all" \
    is_equal "$(job_field "$work/stats.json" claude-job unreportedTokens) $(job_field "$work/stats.json" claude-job seconds.runs)" "1 5"
check "jugi stats --json: the longest Claude run is the one from more than a week ago" \
    is_equal "$(job_field "$work/stats.json" claude-job seconds.most) $(job_field "$work/stats.json" claude-job seconds.mostRun)" "600 $old"
check "jugi stats --json: the Codex job's tokens keep its reasoning" \
    is_equal "$(job_field "$work/stats.json" codex-job tokenTotal.input) $(job_field "$work/stats.json" codex-job tokenTotal.reasoning)" "815 124"
check "jugi stats --json: no cost for Codex and no tokens for a job without runs" \
    is_equal "$(job_field "$work/stats.json" codex-job costTotalUSD)$(job_field "$work/stats.json" empty-job tokenTotal)$(job_field "$work/stats.json" empty-job since)" ""
check "jugi stats --json: the Claude job's cost is the decimal sum of its runs" \
    is_equal "$(json_text "$work/stats.json" claude-job costTotalUSD)" 0.59
for job in claude-job codex-job blocked-job; do
    check "jugi stats --json: the disk of $job is what du counts" \
        is_equal "$(job_field "$work/stats.json" $job diskTotalBytes)" "$(($(du_kib "$JUGI_HOME/runs/$job") * 1024))"
done

"$jugi" stats claude-job >"$work/detail.out" 2>>"$work/output.log"
check "jugi stats claude-job exits 0" is_equal $? 0
tail -n +4 "$work/detail.out" >"$work/detail-table.txt"
check "jugi stats claude-job: one line per row, lined up" table_ok "$work/detail-table.txt"
check "jugi stats claude-job: the runs by outcome" has "$work/detail.out" "6: 5 succeeded, 1 skipped"
check "jugi stats claude-job: the run that reported no tokens" has "$work/detail.out" "620K in all, over 4 runs; 1 other run whose agent started reported none"
check "jugi stats claude-job: the run that used the most tokens" has "$work/detail.out" "typical 55K, most 500K in run $old"
check "jugi stats claude-job: the tokens by kind" has "$work/detail.out" "input 1.7K, cache read 553K, cache write 52.5K, output 12.9K"
check "jugi stats claude-job: the longest run and the timeout" \
    has "$work/detail.out" "longest 10m 0s in run $old, over the 5 runs whose agent started and that ended"
check "jugi stats claude-job: the disk of each run" has "$work/detail.out" "in 6 run folders"
add_job stopped-job
quiet write_run stopped-job 3 120 '{"kind": "succeeded", "summary": "Wrote the digest."}' null null
stopped=$(time_at 1 0 %Y%m%dT%H%M%SZ)-s
mkdir "$JUGI_HOME/runs/stopped-job/$stopped"
printf '{"schemaVersion": 1, "id": "%s", "jobId": "stopped-job", "trigger": "scheduled", "scheduledFor": "%s", "startedAt": "%s", "endedAt": null, "pid": 4242, "outcome": null, "agent": "claude", "model": null, "effort": null, "sessionId": null, "costUSD": null, "tokens": null}\n' \
    "$stopped" "$(time_at 1 0 %Y-%m-%dT%H:%M:%SZ)" "$(time_at 1 0 %Y-%m-%dT%H:%M:%SZ)" >"$JUGI_HOME/runs/stopped-job/$stopped/run.json"
echo '{}' >"$JUGI_HOME/runs/stopped-job/$stopped/command.json"
"$jugi" stats stopped-job >"$work/stopped.out" 2>>"$work/output.log"
check "jugi stats stopped-job: the time counts only the run whose agent started and that ended, not the one that stopped" \
    sh -c 'grep -qF "2: 1 succeeded, 1 failed" "$1" && grep -qF "longest 2m 0s in run $2, over the 1 run whose agent started and that ended" "$1"' \
    - "$work/stopped.out" "$(time_at 3 0 %Y%m%dT%H%M%SZ)-s"
"$jugi" stats mixed-job >"$work/mixed.out" 2>>"$work/output.log"
check "jugi stats mixed-job: the runs by outcome in full" has "$work/mixed.out" "5: 1 succeeded, 1 blocked, 1 failed, 1 timed out, 1 skipped"
"$jugi" stats codex-job >"$work/codex-detail.out" 2>>"$work/output.log"
check "jugi stats codex-job: no cost, and the reasoning among the output" \
    sh -c 'grep -qF "none: Codex reports no cost" "$1" && grep -qF "output 252 with 124 reasoning" "$1"' - "$work/codex-detail.out"

"$jugi" stats --days 7 >"$work/week.out" 2>>"$work/output.log"
check "jugi stats --days 7 exits 0" is_equal $? 0
check "jugi stats --days 7: leaves out the run of more than a week ago" \
    row_is "$work/week.out" claude-job 5 "4 succeeded, 1 skipped" "*" "3m 0s" 20K 120K '$0.04' '$0.19' "*"
check "jugi stats --days 7: says which runs it counts" has "$work/week.out" "Counts the runs of the last 7 days."
"$jugi" stats claude-job --days 7 --json >"$work/week.json" 2>>"$work/output.log"
check "jugi stats claude-job --days 7 --json: one job, its window, and the disk of the runs in it" \
    is_equal "$(field "$work/week.json" id) $(field "$work/week.json" runs) $(field "$work/week.json" diskTotalBytes)" \
    "claude-job 5 $(($(du_kib $(find "$JUGI_HOME/runs/claude-job" -mindepth 1 -maxdepth 1 -type d ! -name "$old")) * 1024))"
check "jugi stats claude-job --days 7 --json: the start of the window" sh -c '[ -n "$(plutil -extract since raw -o - "$1")" ]' - "$work/week.json"
"$jugi" stats claude-job --days 40 >"$work/long.out" 2>>"$work/output.log"
check "jugi stats --days 40: says that the job keeps 30 days of runs" has "$work/long.out" "claude-job keeps only 30 days of runs."
"$jugi" stats claude-job --days 9223372036854775807 --json >"$work/all.json" 2>>"$work/output.log"
check "jugi stats --days past 1970 counts every run, from 1970" \
    is_equal "$(field "$work/all.json" runs) $(field "$work/all.json" since)" "6 1970-01-01T00:00:00Z"
"$jugi" stats --days 0 >/dev/null 2>"$work/err"
code=$?
check "jugi stats --days 0 fails and says why" sh -c '[ "$1" != 0 ] && grep -qF -- "--days must be at least 1." "$2"' - "$code" "$work/err"

show
show claude-job
show codex-job
show --days 7

python3 -c '
import fcntl, sys, time
f = open(sys.argv[1], "a")
fcntl.lockf(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
print("locked", flush=True)
time.sleep(600)
' "$JUGI_HOME/runs/running-job/.lock" >"$work/lock.out" 2>&1 &
holder=$!
i=0
while ! grep -q locked "$work/lock.out" && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
"$jugi" stats >"$work/running.out" 2>>"$work/output.log"
check "jugi stats: the newest run is running while something holds the job lock" \
    row_is "$work/running.out" running-job 1 "1 running" - - none none none none "*"
kill "$holder"
holder=""

# A run takes the job lock before it writes its record, so a run that starts while jugi stats reads the runs can leave
# a record with no ending that jugi stats reads after it found the lock free. A small library, which the dynamic linker
# loads into jugi stats here, holds jugi stats after its first look at the lock until the lock is taken, so only its
# second look tells the run that is going from one that stopped.
cat >"$work/pause.c" <<'EOF'
#include <fcntl.h>
#include <stdarg.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <unistd.h>

static int looks;

static int paused_fcntl(int fd, int cmd, ...) {
    va_list args;
    va_start(args, cmd);
    void *argument = va_arg(args, void *);
    va_end(args);
    int result = fcntl(fd, cmd, argument);
    if (cmd == F_GETLK && looks++ == 0) {
        close(open(getenv("LOOKED"), O_WRONLY | O_CREAT, 0600));
        struct stat info;
        while (stat(getenv("TAKEN"), &info) != 0) usleep(1000);
    }
    return result;
}

__attribute__((used, section("__DATA,__interpose"))) static const struct { const void *replacement, *replacee; }
    interposers[] = {{(const void *)paused_fcntl, (const void *)fcntl}};
EOF
if quiet cc -dynamiclib "$work/pause.c" -o "$work/pause.dylib"; then
    add_job race-job
    quiet write_run race-job 2 60 '{"kind": "succeeded", "summary": "Wrote the digest."}' null null
    race=$(time_at 0 0 %Y%m%dT%H%M%SZ)-s
    mkdir "$JUGI_HOME/runs/race-job/$race"
    printf '{"schemaVersion": 1, "id": "%s", "jobId": "race-job", "trigger": "scheduled", "scheduledFor": "%s", "startedAt": "%s", "endedAt": null, "pid": 4242, "outcome": null, "agent": "claude", "model": null, "effort": null, "sessionId": null, "costUSD": null, "tokens": null}\n' \
        "$race" "$(time_at 0 0 %Y-%m-%dT%H:%M:%SZ)" "$(time_at 0 0 %Y-%m-%dT%H:%M:%SZ)" >"$JUGI_HOME/runs/race-job/$race/run.json"
    : >"$JUGI_HOME/runs/race-job/.lock"
    python3 - "$jugi" "$work/pause.dylib" "$JUGI_HOME/runs/race-job/.lock" "$work" "$work/race.json" <<'EOF' 2>>"$work/output.log"
import fcntl, os, subprocess, sys, time
jugi, library, lock_path, work, out = sys.argv[1:]
looked, taken = os.path.join(work, "looked"), os.path.join(work, "taken")
environment = dict(os.environ, DYLD_INSERT_LIBRARIES=library, LOOKED=looked, TAKEN=taken)
stats = subprocess.Popen([jugi, "stats", "race-job", "--json"], stdout=open(out, "w"), env=environment)
deadline = time.monotonic() + 30
while not os.path.exists(looked):
    if stats.poll() is not None or time.monotonic() > deadline:
        stats.kill()
        sys.exit("jugi stats did not look at the job lock")
    time.sleep(0.005)
lock = open(lock_path, "a")
fcntl.lockf(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
open(taken, "w").close()
sys.exit(stats.wait(timeout=30))
EOF
    check "jugi stats: a run that takes the job lock while jugi stats reads the runs is running, not stopped" \
        is_equal "$? $(field "$work/race.json" outcomes.running) $(field "$work/race.json" outcomes.failed)" "0 1 0"
    quiet "$jugi" rm race-job
else
    check "cc builds the library that holds jugi stats between its looks at the job lock" false
fi

sealed="$(find "$JUGI_HOME/runs/codex-job" -mindepth 1 -maxdepth 1 -type d | sort | head -n 1)/sealed"
mkdir "$sealed"
echo "Kept apart." >"$sealed/notes.txt"
chmod 000 "$sealed"
sealed_kib=$(du_kib "$JUGI_HOME/runs/codex-job" 2>/dev/null)
"$jugi" stats >"$work/sealed.out" 2>"$work/sealed.err"
code=$?
check "jugi stats of a run folder that holds a folder it cannot read exits 1 and names that folder" \
    sh -c '[ "$1" = 1 ] && grep -qxF "Error: $2: Permission denied" "$3"' - "$code" "$sealed" "$work/sealed.err"
check "jugi stats of a run folder that holds a folder it cannot read shows the job with the disk that du counts" \
    row_is "$work/sealed.out" codex-job 2 "2 succeeded" "*" "*" 13.8K 27.6K none none "$sealed_kib KiB"
"$jugi" stats codex-job --json >"$work/sealed.json" 2>>"$work/output.log"
code=$?
check "jugi stats codex-job --json of that run folder prints the disk that du counts and exits 1" \
    is_equal "$code $(field "$work/sealed.json" diskTotalBytes)" "1 $((sealed_kib * 1024))"
chmod 700 "$sealed"
sealed=""

broken="$JUGI_HOME/runs/empty-job/$(time_at 0 0 %Y%m%dT%H%M%SZ)-s"
mkdir -p "$broken"
echo '{"schemaVersion": 1,' >"$broken/run.json"
"$jugi" stats empty-job --json >"$work/broken.json" 2>"$work/broken.err"
code=$?
check "jugi stats of a run.json that cannot be read exits 1 and names the file" \
    sh -c '[ "$1" = 1 ] && grep -qF "$2/run.json" "$3"' - "$code" "$broken" "$work/broken.err"
check "jugi stats of a run.json that cannot be read counts the folder only on disk" \
    is_equal "$(field "$work/broken.json" runs) $(field "$work/broken.json" diskTotalBytes)" "0 $(($(du_kib "$broken") * 1024))"

if [ "$failures" -gt 0 ]; then
    echo "$failures check(s) failed. Output of the jugi commands:"
    cat "$work/output.log"
    exit 1
fi
echo "All checks passed."
