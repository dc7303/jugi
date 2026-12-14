#!/bin/sh
# Live checks for P3 against the real Claude Code, with model haiku and effort low. Runs against a fresh temporary
# JUGI_HOME and temporary folders, so it never touches ~/.jugi, the agent's login, or the GitHub CLI's login.
# The agent keeps its own transcripts of these runs in its session store, as it does for every run.
# Usage: p3-run-claude.sh [check...]. Given check numbers, it runs only those. Check 3 needs 2, and checks 5, 6, and 7
# need 1. The permission check is 8.
set -u

# As if started from inside an agent's session. Check 6 shows that no run sees these.
export CLAUDECODE=1 CLAUDE_CODE_ENTRYPOINT=cli

root=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export JUGI_HOME="$work/home"
mkdir -p "$work/trivial" "$work/github" "$work/login" "$work/empty-gh" "$work/empty-claude"
failures=0
cost=0
checks=" $* "

# True when the text $1 contains the text $2.
has() {
    case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac
}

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

want() {
    [ "$checks" = "  " ] || case "$checks" in *" $1 "*) return 0 ;; *) return 1 ;; esac
}

# Reads a value from a JSON file. Prints nothing when the value is missing or null.
field() {
    plutil -extract "$2" raw -o - "$1" 2>/dev/null
}

# Starts a run of job $1, keeps its final run.json in $work/$1.json, its exit code in $code, and adds its cost.
run() {
    "$jugi" run "$1" --json >"$work/$1.json" 2>>"$work/output.log"
    code=$?
    spent=$(field "$work/$1.json" costUSD) && cost=$(echo "$cost + $spent" | bc -l)
}

# The status kind that `jugi list --json` shows for job $1.
status_of() {
    "$jugi" list --json >"$work/list.json" 2>>"$work/output.log" || return 1
    i=0
    while id=$(field "$work/list.json" "$i.id"); do
        if [ "$id" = "$1" ]; then
            field "$work/list.json" "$i.status.kind"
            return
        fi
        i=$((i + 1))
    done
}

outcome_of() {
    echo "exit $code, $(field "$work/$1.json" outcome.kind) $(field "$work/$1.json" outcome.reason) $(field "$work/$1.json" outcome.on)"
}

run_folder() {
    echo "$JUGI_HOME/runs/$1/$(field "$work/$1.json" id)"
}

# The jugi edit commands that the fix of job $1's last run names, one per line.
edit_commands() {
    field "$work/$1.json" outcome.fix | awk '{
        n = split($0, sentences, /\. /)
        for (i = 1; i <= n; i++) {
            sentence = sentences[i]
            sub(/\.$/, "", sentence)
            at = index(sentence, "run jugi edit ")
            if (at) print substr(sentence, at + 4)
        }
    }'
}

# Runs one command that edit_commands printed, with the jugi under test.
apply_edit() {
    eval "quiet \"\$jugi\" ${1#jugi }"
}

if quiet swift build --package-path "$root" -c release --product jugi; then
    pass "release build"
else
    fail "release build"
    cat "$work/output.log"
    exit 1
fi
jugi="$(swift build --package-path "$root" -c release --show-bin-path)/jugi"
sentinel="sentinel-$(uuidgen)"
common="--hourly --model haiku --effort low --timeout-minutes 5"

# 1. A trivial job succeeds, and the agent's transcript records the effort.
if want 1; then
    # shellcheck disable=SC2086
    quiet "$jugi" add trivial $common --cwd "$work/trivial" --env "JUGI_LIVE_SENTINEL=$sentinel" \
        --precheck 'test -z "${CLAUDECODE-}" && test -z "${CLAUDE_CODE_ENTRYPOINT-}"' \
        --prompt "Reply with the single word ready."
    run trivial
    session=$(field "$work/trivial.json" sessionId)
    transcript=$(find "$HOME/.claude/projects" -maxdepth 2 -name "$session.jsonl" 2>/dev/null | head -1)
    if [ "$code" = 0 ] && [ "$(field "$work/trivial.json" outcome.kind)" = succeeded ] && [ -n "$transcript" ] &&
        grep -q '"effort":"low"' "$transcript"; then
        pass "1 a trivial job succeeds, and its transcript records \"effort\":\"low\""
    else
        fail "1 a trivial job succeeds, and its transcript records \"effort\":\"low\" ($(outcome_of trivial), transcript ${transcript:-not found})"
    fi
fi

# 2. The GitHub CLI with an empty config folder asks for a login, so the run is blocked.
if want 2; then
    # shellcheck disable=SC2086
    quiet "$jugi" add github $common --cwd "$work/github" --env "GH_CONFIG_DIR=$work/empty-gh" \
        --extra-arg=--allowedTools --extra-arg "Bash(gh api user:*)" \
        --prompt "Run this command once: gh api user --jq 'has(\"login\")'. The task is done when it prints true."
    run github
    github_status=$(status_of github)
    if [ "$code" = 2 ] && [ "$(field "$work/github.json" outcome.kind)" = blocked ] &&
        [ "$(field "$work/github.json" outcome.reason)" = authentication ] && [ "$github_status" = needsAttention ]; then
        pass "2 a GitHub CLI without a login blocks the run on authentication, exit 2, and the job needs attention (on: $(field "$work/github.json" outcome.on))"
    else
        fail "2 a GitHub CLI without a login blocks the run on authentication ($(outcome_of github), status ${github_status:-none})"
    fi
fi

# 3. Removing the empty config folder from the job fixes it.
if want 3; then
    if ! command -v gh >/dev/null || ! gh auth status >/dev/null 2>&1; then
        echo "SKIP 3 the GitHub CLI on this machine is not logged in, so a run cannot succeed after the fix"
    else
        quiet "$jugi" edit github --unset-env GH_CONFIG_DIR
        run github
        github_status=$(status_of github)
        if [ "$code" = 0 ] && [ "$(field "$work/github.json" outcome.kind)" = succeeded ] && [ "$github_status" = idle ]; then
            pass "3 after jugi edit --unset-env GH_CONFIG_DIR, the run succeeds and the job is idle again"
        else
            fail "3 after jugi edit --unset-env GH_CONFIG_DIR, the run succeeds ($(outcome_of github), status ${github_status:-none})"
        fi
    fi
fi

# 4. An agent without a login blocks the run before the agent starts.
if want 4; then
    # shellcheck disable=SC2086
    quiet "$jugi" add login $common --cwd "$work/login" --env "CLAUDE_CONFIG_DIR=$work/empty-claude" --prompt "Reply with ready."
    run login
    folder=$(run_folder login)
    if [ "$code" = 2 ] && [ "$(field "$work/login.json" outcome.kind)" = blocked ] &&
        [ "$(field "$work/login.json" outcome.on)" = "Claude Code" ] &&
        [ ! -e "$folder/command.json" ] && [ ! -e "$folder/events.jsonl" ] && [ -z "$(field "$work/login.json" costUSD)" ]; then
        pass "4 an agent without a login blocks the run on Claude Code, and the agent never started"
    else
        fail "4 an agent without a login blocks the run on Claude Code ($(outcome_of login), files: $(ls "$folder" | tr '\n' ' '))"
    fi
fi

# 5. jugi open prints the command that resumes the session of check 1.
if want 5; then
    "$jugi" open trivial --print >"$work/open.out" 2>>"$work/output.log"
    if [ -n "$session" ] && grep -qF -- "--resume $session" "$work/open.out" && [ -n "$transcript" ]; then
        pass "5 jugi open --print resumes the session of check 1, which is in the agent's session store"
    else
        fail "5 jugi open --print resumes the session of check 1 (session ${session:-none}, transcript ${transcript:-not found})"
    fi
fi

# 6. This script runs with CLAUDECODE and CLAUDE_CODE_ENTRYPOINT set. Check 1's precheck failed if the run had them.
if want 6; then
    command="$(run_folder trivial)/command.json"
    executable=$(field "$command" executable)
    if [ "$(field "$work/trivial.json" outcome.kind)" = succeeded ] && [ "$(field "$command" jobEnv.0)" = JUGI_LIVE_SENTINEL ] &&
        ! grep -qF "$sentinel" "$command" && [ -x "$executable" ]; then
        pass "6 started with CLAUDECODE=1 and CLAUDE_CODE_ENTRYPOINT=cli, the run had neither, and command.json holds no env value"
    else
        fail "6 started with CLAUDECODE=1 and CLAUDE_CODE_ENTRYPOINT=cli, the run had neither ($(outcome_of trivial))"
    fi
fi

# 7. script gives jugi a terminal, as a terminal app does. An interactive shell that shares it is stopped until the
# shell's 20-second limit passes, and the run falls back to a shell that is not interactive.
if want 7; then
    /usr/bin/time -p /usr/bin/script -q /dev/null "$jugi" run trivial --dry-run --json </dev/null >"$work/terminal.out" 2>"$work/terminal.time"
    code=$?
    took=$(awk '/^real/ { print $2 }' "$work/terminal.time")
    tr -d '\r' <"$work/terminal.out" | sed '1s/^[^{]*//' >"$work/terminal.json"
    mode=$(field "$work/terminal.json" shell | sed "s|^$HOME|~|")
    if [ "$code" = 0 ] && [ "${mode% -l -i}" != "$mode" ] && awk -v took="${took:-99}" 'BEGIN { exit !(took < 10) }'; then
        pass "7 in a terminal, jugi run --dry-run used $mode and took $took s"
    else
        fail "7 in a terminal, jugi run --dry-run uses an interactive login shell within 10 s (exit $code, shell ${mode:-none}, took ${took:-unknown} s)"
        cat "$work/terminal.out" "$work/terminal.time" >>"$work/output.log"
    fi
fi

# 8. Claude Code's own permission rules deny a command that creates a file, because the job runs in manual mode and
# loads only the settings of its own folder, which has none, so no allow rule of this Mac's Claude Code applies and no
# settings file changes. The run is blocked on Claude Code permissions, and after the jugi edit command that the
# block names, exactly as written, the same command succeeds.
if want 8; then
    mkdir -p "$work/permissions"
    # shellcheck disable=SC2086
    quiet "$jugi" add permissions $common --cwd "$work/permissions" --permission manual \
        --extra-arg=--setting-sources --extra-arg=project \
        --prompt "Run this shell command once, exactly as written: touch jugi-live-mark.txt. The task is done when the file exists."
    run permissions
    blocked="$(outcome_of permissions): $(field "$work/permissions.json" outcome.fix)"
    edits=$(edit_commands permissions)
    if ! has "$blocked" "exit 2, blocked permission Claude Code permissions" || [ "$(echo "$edits" | grep -c .)" != 1 ]; then
        fail "8 a command that Claude Code's rules deny blocks the run on Claude Code permissions and names one jugi edit command ($blocked)"
    else
        apply_edit "$edits"
        run permissions
        if [ "$code" = 0 ] && [ "$(field "$work/permissions.json" outcome.kind)" = succeeded ] && [ -e "$work/permissions/jugi-live-mark.txt" ]; then
            pass "8 a command that Claude Code's rules deny blocks the run on Claude Code permissions, and after the command that the block names, the run succeeds. The block said:"
            echo "    $blocked"
        else
            fail "8 after $edits, the run succeeds ($(outcome_of permissions))"
        fi
    fi
fi

[ -n "${executable-}" ] && echo "Runs started $(echo "$executable" | sed "s|^$HOME|~|") with the environment of $(field "$command" shell)."
echo "The runs cost \$$(printf '%.4f' "$cost") in total."

if [ "$failures" -gt 0 ]; then
    echo "$failures check(s) failed. Output of the jugi commands:"
    sed "s|$HOME|~|g" "$work/output.log"
    exit 1
fi
echo "All checks passed."
