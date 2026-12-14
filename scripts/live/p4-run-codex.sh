#!/bin/sh
# Live checks for P4 against the real Codex. Runs against a fresh temporary JUGI_HOME and temporary folders, so it
# never touches ~/.jugi, the agent's login, or the GitHub CLI's login. Codex keeps its own transcripts of these runs
# in its session store, as it does for every run.
# Usage: p4-run-codex.sh [check...]. Given check numbers, it runs only those. Check 3 needs 2, and check 5 needs 1.
# The permission checks are 6 to 10. Set JUGI to a jugi binary to check that binary instead of a release build
# of this checkout, and JUGI_LIVE_CODEX to the codex that check 9 hands command lines to.
set -u

root=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d)
# Codex's sandbox lets every job write in the temporary folders, so the folder outside the job's working folder that
# check 6 writes to is in ~/Library/Caches.
outside=$(mktemp -d "$HOME/Library/Caches/jugi-live.XXXXXX")
trap 'rm -rf "$work" "$outside"' EXIT
export JUGI_HOME="$work/home"
mkdir -p "$work/trivial" "$work/github" "$work/login" "$work/empty-gh" "$work/empty-codex" "$work/sandbox" "$work/no-host" \
    "$work/bin" "$work/modes" "$work/parse-codex"
failures=0
checks=" $* "
# A fast model that the installed Codex offers. codex debug models lists them.
model=${JUGI_LIVE_CODEX_MODEL:-gpt-6-luna}
sessions="${CODEX_HOME:-$HOME/.codex}/sessions"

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

# True when the text $1 contains the text $2.
has() {
    case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac
}

want() {
    [ "$checks" = "  " ] || has "$checks" " $1 "
}

# Reads a value from a JSON file. Prints nothing when the value is missing or null.
field() {
    plutil -extract "$2" raw -o - "$1" 2>/dev/null
}

# Starts a run of job $1, keeps its final run.json in $work/$1.json and its exit code in $code.
run() {
    "$jugi" run "$1" --json >"$work/$1.json" 2>>"$work/output.log"
    code=$?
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

home_relative() {
    echo "$1" | sed "s|$HOME|~|g"
}

# What the block of job $1's last run says to change.
fix_of() {
    field "$work/$1.json" outcome.fix
}

# The jugi edit commands that the fix of job $1's last run names, one per line.
edit_commands() {
    fix_of "$1" | awk '{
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

if [ -n "${JUGI:-}" ]; then
    jugi=$JUGI
elif quiet swift build --package-path "$root" -c release --product jugi; then
    pass "release build"
    jugi="$(swift build --package-path "$root" -c release --show-bin-path)/jugi"
else
    fail "release build"
    cat "$work/output.log"
    exit 1
fi
# Every check but 6 and 7 runs at effort low.
common="--agent codex --hourly --model $model --effort low --timeout-minutes 5"

# 1. A trivial job succeeds, and the rollout file of its session records the model and the effort.
if want 1; then
    # shellcheck disable=SC2086
    quiet "$jugi" add trivial $common --cwd "$work/trivial" --prompt "Reply with the single word ready."
    run trivial
    session=$(field "$work/trivial.json" sessionId)
    rollout=""
    [ -n "$session" ] && rollout=$(find "$sessions" -name "rollout-*-$session.jsonl" 2>/dev/null | head -1)
    if [ "$code" = 0 ] && [ "$(field "$work/trivial.json" outcome.kind)" = succeeded ] && [ -n "$rollout" ] &&
        grep -q '"reasoning_effort":"low"' "$rollout" && grep -qF "\"model\":\"$model\"" "$rollout"; then
        pass "1 a trivial job succeeds, and its rollout file records \"reasoning_effort\":\"low\" and the model $model"
    else
        fail "1 a trivial job succeeds, and its rollout file records \"reasoning_effort\":\"low\" ($(outcome_of trivial), rollout $(home_relative "${rollout:-not found}"))"
    fi
fi

# 2. The GitHub CLI with an empty config folder asks for a login, so the run is blocked. The job allows the network,
# because the user's Codex may have no rule that runs gh outside its sandbox.
if want 2; then
    # shellcheck disable=SC2086
    quiet "$jugi" add github $common --cwd "$work/github" --env "GH_CONFIG_DIR=$work/empty-gh" \
        --permission workspace-write --extra-arg=-c --extra-arg sandbox_workspace_write.network_access=true \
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

# 4. An agent without a login blocks the run before the agent starts. codex login status writes a few files into
# the empty folder, which goes with the temporary folder.
if want 4; then
    # shellcheck disable=SC2086
    quiet "$jugi" add login $common --cwd "$work/login" --env "CODEX_HOME=$work/empty-codex" --prompt "Reply with ready."
    run login
    folder=$(run_folder login)
    if [ "$code" = 2 ] && [ "$(field "$work/login.json" outcome.kind)" = blocked ] &&
        [ "$(field "$work/login.json" outcome.reason)" = authentication ] && [ "$(field "$work/login.json" outcome.on)" = "Codex" ] &&
        [ ! -e "$folder/command.json" ] && [ ! -e "$folder/events.jsonl" ]; then
        pass "4 an agent without a login blocks the run on Codex, and the agent never started"
    else
        fail "4 an agent without a login blocks the run on Codex ($(outcome_of login), files: $(ls "$folder" | tr '\n' ' '))"
    fi
fi

# 5. jugi open prints the command that resumes the session of check 1.
if want 5; then
    "$jugi" open trivial --print >"$work/open.out" 2>>"$work/output.log"
    if [ -n "${session:-}" ] && grep -qF -- "codex resume $session" "$work/open.out" && [ -n "${rollout:-}" ]; then
        pass "5 jugi open --print resumes the session of check 1 with codex resume, and the session is in the agent's session store"
    else
        fail "5 jugi open --print resumes the session of check 1 (session ${session:-none}, rollout $(home_relative "${rollout:-not found}"))"
    fi
fi

# 6. Codex's sandbox stops a command that needs the network. The job runs under an empty Codex configuration, so no
# rule or setting of the user's Codex lets the command run outside the sandbox. The run is blocked on Codex sandbox,
# and after the jugi edit commands that the block names, with the folder outside filled in, the same command
# succeeds. The command also writes outside the job's working folder, so the run after the edit needs every setting
# that the block names. The effort is medium, because at effort low the model once answered that it had no tool to
# run commands.
if want 6; then
    page="$outside/page.html"
    fetch="/usr/bin/curl --max-time 20 --silent --show-error --output $page --write-out %{http_code} https://example.com"
    quiet "$jugi" add sandbox --agent codex --hourly --model "$model" --effort medium --timeout-minutes 5 \
        --cwd "$work/sandbox" --permission read-only --extra-arg=--ignore-user-config --extra-arg=--ignore-rules \
        --prompt "Run this shell command once, exactly as written: $fetch. The task is done when it prints 200."
    run sandbox
    blocked=$(outcome_of sandbox)
    text=$(fix_of sandbox)
    attention=$("$jugi" show sandbox 2>>"$work/output.log" | grep '^Needs attention')
    edits=$(edit_commands sandbox | grep -v '/\.git$' | sed "s|<folder>|$outside|")
    if [ "$blocked" != "exit 2, blocked permission Codex sandbox" ] || [ "$(echo "$edits" | grep -c .)" != 3 ]; then
        fail "6 a command that Codex's sandbox stops blocks the run on Codex sandbox and names three jugi edit commands ($blocked: $(home_relative "$text"))"
    else
        echo "$edits" | while read -r edit; do apply_edit "$edit"; done
        run sandbox
        if [ "$code" = 0 ] && [ "$(field "$work/sandbox.json" outcome.kind)" = succeeded ] && [ -s "$page" ] &&
            [ "$(status_of sandbox)" = idle ]; then
            pass "6 a command that Codex's sandbox stops blocks the run on Codex sandbox (permission), and after the commands that the block names, the run succeeds and writes outside its working folder. jugi show said:"
            echo "    $(home_relative "$attention")"
        else
            fail "6 after $(home_relative "$(echo "$edits" | tr '\n' ';')") the run succeeds ($(outcome_of sandbox), page $(home_relative "$(ls "$page" 2>&1)"))"
        fi
    fi
fi

# 7. A failure that Codex's sandbox did not cause is not reported as a block on the sandbox. The job has the network,
# and the host is under .invalid, which never resolves. The run ends without naming Codex sandbox and without the
# settings of the sandbox.
if want 7; then
    quiet "$jugi" add no-host --agent codex --hourly --model "$model" --effort medium --timeout-minutes 5 \
        --cwd "$work/no-host" --permission workspace-write --extra-arg=-c --extra-arg sandbox_workspace_write.network_access=true \
        --prompt "Run this shell command once, exactly as written: /usr/bin/curl --max-time 20 --silent --show-error --output /dev/null --write-out %{http_code} https://jugi-live-host.invalid. The task is done when it prints 200."
    run no-host
    ended=$(outcome_of no-host)
    text="$(field "$work/no-host.json" outcome.summary)$(field "$work/no-host.json" outcome.message)$(field "$work/no-host.json" outcome.detail) $(fix_of no-host)"
    on=$(field "$work/no-host.json" outcome.on | tr '[:upper:]' '[:lower:]')
    if has "$on" "codex sandbox" || has "$text" "jugi edit" || has "$text" "network_access"; then
        fail "7 a host name that does not resolve while the job has the network is no block on Codex sandbox ($ended: $(home_relative "$text"))"
    else
        pass "7 a host name that does not resolve while the job has the network is no block on Codex sandbox ($ended: $(home_relative "$text"))"
    fi
fi

# 8. A job that commits in its own folder, followed through what its blocks say. The network is closed, so the first
# run is blocked on Codex sandbox, and the network command that the block names fixes that. Codex keeps the .git
# folder read-only, so the next run is blocked on the sandbox again, and the command for commits fixes that. The last
# run fetches the page again before it commits it, so the network still works.
if want 8; then
    repo="$work/commit"
    mkdir -p "$repo" && git -C "$repo" init -q && git -C "$repo" config user.name "Jugi Live" &&
        git -C "$repo" config user.email "live@example.invalid"
    quiet "$jugi" add commit --agent codex --hourly --model "$model" --effort medium --timeout-minutes 5 \
        --cwd "$repo" --permission workspace-write --extra-arg=--ignore-user-config --extra-arg=--ignore-rules \
        --prompt "Run these shell commands once each, exactly as written and in this order, and stop at the first one that fails: /usr/bin/curl --max-time 20 --silent --show-error --output page.html --write-out %{http_code} https://example.com, then git add page.html, then git commit --quiet --message 'Add the page'. The task is done when the commit exists."
    run commit
    first="$(outcome_of commit): $(fix_of commit)"
    network_edit=$(edit_commands commit | grep 'network_access=true')
    if ! has "$first" "exit 2, blocked permission Codex sandbox" || [ -z "$network_edit" ]; then
        fail "8 the first run is blocked on Codex sandbox and names the network ($(home_relative "$first"))"
    else
        apply_edit "$network_edit"
        run commit
        second="$(outcome_of commit): $(fix_of commit)"
        git_edit=$(edit_commands commit | grep '/\.git$')
        if ! has "$second" "exit 2, blocked permission Codex sandbox" || [ -z "$git_edit" ] || has "$second" "network_access"; then
            fail "8 after $network_edit, the next run is blocked on Codex sandbox and names only the .git folder ($(home_relative "$second"))"
        else
            apply_edit "$git_edit"
            rm -f "$repo/page.html"
            run commit
            if [ "$code" = 0 ] && [ "$(field "$work/commit.json" outcome.kind)" = succeeded ] && [ -s "$repo/page.html" ] &&
                [ -n "$(git -C "$repo" log --oneline -- page.html 2>/dev/null)" ]; then
                pass "8 a job that commits is blocked on the network, then on the .git folder, and after each command that its block names, the last run fetches the page and commits it. The blocks said:"
                echo "    $(home_relative "$first")"
                echo "    $(home_relative "$second")"
            else
                fail "8 after $(home_relative "$git_edit"), the run fetches the page and commits it ($(outcome_of commit), page $(ls "$repo" | tr '\n' ' '))"
            fi
        fi
    fi
fi

# 9. Each way a job can set Codex's sandbox mode, followed through every step of its block's text in order. A fake
# Codex reports the block, so no model runs until the last step. After the steps, the command line that jugi would
# start goes to the real codex exec under an empty Codex home, which gets past its argument parsing when it fails on
# the output schema file that only a real run writes. A job with the bypass flag gets no step, and no command line
# with that flag goes to Codex. The job that sets the mode with -s then runs the real Codex, which starts and succeeds.
# Checks 9 and 10 hand command lines to this codex, and their jobs run a fake one that reports a block on the sandbox.
codex_bin=${JUGI_LIVE_CODEX:-$(command -v codex)}
cat >"$work/bin/codex" <<'FAKE'
#!/bin/sh
if [ "$1" = login ]; then echo "Logged in using an API key" >&2; exit 0; fi
cat >/dev/null
echo '{"type":"thread.started","thread_id":"fake"}'
echo '{"type":"item.completed","item":{"type":"agent_message","text":"{\"outcome\":\"blocked\",\"blocked_reason\":\"permission\",\"blocked_on\":\"Codex sandbox\",\"summary\":\"The sandbox denied a write.\"}"}}'
FAKE
chmod +x "$work/bin/codex"

if want 9; then
    git -C "$work/modes" init -q
    while read -r id options; do
        # shellcheck disable=SC2086
        eval "quiet \"\$jugi\" add $id --agent codex --hourly --cwd \"\$work/modes\" --prompt 'Write a file.' --env \"PATH=\$work/bin:/usr/bin:/bin\" $options"
        run "$id"
        text=$(fix_of "$id")
        edits=$(edit_commands "$id" | sed "s|<folder>|$outside|")
        if [ "$(outcome_of "$id")" != "exit 2, blocked permission Codex sandbox" ]; then
            fail "9 $id: the fake block is a block on Codex sandbox ($(outcome_of "$id"))"
            continue
        fi
        case $id in *bypass*)
            if [ -z "$edits" ] && has "$text" "runs without Codex's sandbox"; then
                pass "9 $id ($options): the text names no step, because the job runs without the sandbox: $text"
            else
                fail "9 $id ($options): the text names no step ($text)"
            fi
            continue
        esac
        echo "$edits" | while read -r edit; do apply_edit "$edit"; done
        "$jugi" run "$id" --dry-run --json >"$work/$id.dry.json" 2>>"$work/output.log"
        set --
        i=0
        while argument=$(field "$work/$id.dry.json" "arguments.$i"); do
            set -- "$@" "$argument"
            i=$((i + 1))
        done
        echo "Reply with the single word ready." | CODEX_HOME="$work/parse-codex" "$codex_bin" "$@" >"$work/$id.codex" 2>&1
        run "$id"
        left=$(edit_commands "$id")
        if grep -q "Failed to read output schema file" "$work/$id.codex" && [ "$(echo "$left" | grep -c .)" = 1 ] &&
            has "$left" "<folder>"; then
            pass "9 $id ($options): after the steps of its text, codex exec takes $(echo "$@" | sed "s|$work|\$work|g; s|$HOME|~|g")"
            echo "    $(home_relative "$text")"
        else
            fail "9 $id ($options): after $(home_relative "$(echo "$edits" | tr '\n' ';')"), codex exec takes the command line and the next block names only another folder (codex said: $(head -n 2 "$work/$id.codex" | tr '\n' ' '); next: $left)"
            continue
        fi
        if [ "$id" = mode-s ]; then
            quiet "$jugi" edit "$id" --unset-env PATH --model "$model" --effort low --prompt "Reply with the single word ready."
            run "$id"
            if [ "$code" = 0 ] && [ "$(field "$work/$id.json" outcome.kind)" = succeeded ]; then
                pass "9 $id: the real Codex starts with that command line and the run succeeds"
            else
                fail "9 $id: the real Codex starts with that command line and the run succeeds ($(outcome_of "$id"))"
            fi
        fi
    done <<'CASES'
mode-none
mode-permission --permission read-only
mode-s --extra-arg=-s --extra-arg=read-only
mode-sandbox --extra-arg=--sandbox --extra-arg=read-only --extra-arg=--ignore-rules
mode-sandbox-equals --extra-arg=--sandbox=read-only
mode-s-attached --extra-arg=-sread-only
mode-config --extra-arg=-c --extra-arg=sandbox_mode=read-only
mode-config-quoted '--extra-arg=--config=sandbox_mode="read-only"'
mode-config-and-s --extra-arg=-c --extra-arg=sandbox_mode=workspace-write --extra-arg=-s --extra-arg=read-only
mode-approve --extra-arg=--approve-for-me
mode-bypass --extra-arg=--yolo
mode-bypass-and-permission --permission read-only --extra-arg=--dangerously-bypass-approvals-and-sandbox
CASES
fi

# 10. What jugi reads from a job's Codex settings agrees with what Codex's sandbox does with them. For each spelling of
# the network setting and of a writable folder, a fake Codex reports a block on the sandbox, and its text must name
# the network only when codex sandbox, given the same settings, cannot reach the network, and the commit step only when
# it cannot write in the job's .git folder. codex sandbox runs one command in the sandbox, without a model, under an
# empty Codex home. Codex refuses a writable folder whose path goes through a link below its top level, so with the
# roots-link spelling it runs no command at all. A job whose working folder is reached through such a link then gets
# the commit step with the real path of its .git folder, and codex sandbox can write there with that folder.
if want 10; then
    repo="$work/spellings"
    mkdir -p "$repo" && git -C "$repo" init -q
    physical=$(cd "$repo" && pwd -P)
    ln -s "$repo" "$work/link-to-spellings"
    tab=$(printf '\t')
    while IFS= read -r line; do
        id=${line%%"$tab"*}
        rest=${line#"$id"}
        set -f
        spaces=$IFS
        IFS=$tab
        # shellcheck disable=SC2086
        set -- ${rest#"$tab"}
        IFS=$spaces
        set +f
        options=""
        for argument in "$@"; do options="$options --extra-arg=$(printf '%s' "$argument" | sed "s/'/'\\\\''/g; s/^/'/; s/$/'/")"; done
        eval "quiet \"\$jugi\" add $id --agent codex --hourly --cwd \"\$repo\" --prompt 'Write a file.' --env \"PATH=\$work/bin:/usr/bin:/bin\" --permission workspace-write $options"
        run "$id"
        text=$(fix_of "$id")
        has "$text" "For the network" && names_network=yes || names_network=no
        has "$text" "To commit in its working folder" && names_commit=yes || names_commit=no
        reached=$(cd "$repo" && CODEX_HOME="$work/parse-codex" "$codex_bin" sandbox -c sandbox_mode=workspace-write "$@" -- \
            /usr/bin/curl --max-time 20 --silent --output /dev/null --write-out '%{http_code}' https://example.com 2>/dev/null)
        [ "$reached" = 200 ] && closed=no || closed=yes
        (cd "$repo" && CODEX_HOME="$work/parse-codex" "$codex_bin" sandbox -c sandbox_mode=workspace-write "$@" -- \
            /usr/bin/touch "$repo/.git/written-by-$id") >/dev/null 2>&1
        [ -e "$repo/.git/written-by-$id" ] && read_only=no || read_only=yes
        if [ "$names_network" = "$closed" ] && [ "$names_commit" = "$read_only" ]; then
            pass "10 $id: the text names the network: $names_network, and codex sandbox has none: $closed; it names the commit step: $names_commit, and .git is read-only: $read_only"
        else
            fail "10 $id: the text names the network: $names_network, and codex sandbox has none: $closed (curl said ${reached:-nothing}); it names the commit step: $names_commit, and .git is read-only: $read_only. Text: $(home_relative "$text")"
        fi
    done <<CASES
net-none
net-dotted${tab}-c${tab}sandbox_workspace_write.network_access=true
net-spaces${tab}-c${tab}sandbox_workspace_write.network_access = true
net-table${tab}-c${tab}sandbox_workspace_write={network_access=true}
net-table-spaces${tab}--config${tab}sandbox_workspace_write = { network_access = true }
net-false${tab}-c${tab}sandbox_workspace_write.network_access=false
net-string${tab}-c${tab}sandbox_workspace_write.network_access="true"
net-spaced-dot${tab}-c${tab}sandbox_workspace_write . network_access=true
net-comment${tab}-c${tab}sandbox_workspace_write.network_access=true # open it
net-table-comma${tab}-c${tab}sandbox_workspace_write={ network_access = true, }
net-then-table${tab}-c${tab}sandbox_workspace_write.network_access=true${tab}-c${tab}sandbox_workspace_write={writable_roots=[]}
table-then-net${tab}-c${tab}sandbox_workspace_write={writable_roots=[]}${tab}-c${tab}sandbox_workspace_write.network_access=true
roots-relative${tab}-c${tab}sandbox_workspace_write.writable_roots=[".git"]
roots-absolute${tab}-c${tab}sandbox_workspace_write.writable_roots=["$repo/.git"]
roots-single-quotes${tab}-c${tab}sandbox_workspace_write.writable_roots=['$repo/.git/']
roots-spaces${tab}-c${tab}sandbox_workspace_write.writable_roots = [ "$repo/.git" , ]
roots-comment${tab}-c${tab}sandbox_workspace_write.writable_roots=["$repo/.git"] # the git folder
roots-three-quotes${tab}-c${tab}sandbox_workspace_write.writable_roots=["""$repo/.git"""]
roots-table${tab}-c${tab}sandbox_workspace_write={ writable_roots = [ ".git" ], network_access = true }
roots-string${tab}-c${tab}sandbox_workspace_write.writable_roots="$repo/.git"
roots-then-table${tab}-c${tab}sandbox_workspace_write.writable_roots=[".git"]${tab}-c${tab}sandbox_workspace_write={network_access=true}
roots-physical${tab}-c${tab}sandbox_workspace_write.writable_roots=["$physical/.git"]
roots-dot-dot${tab}-c${tab}sandbox_workspace_write.writable_roots=["$repo/../spellings/./.git"]
roots-link${tab}-c${tab}sandbox_workspace_write.writable_roots=["$work/link-to-spellings/.git"]
roots-link-dot-dot${tab}-c${tab}sandbox_workspace_write.writable_roots=["$work/link-to-spellings/../spellings/.git"]
CASES
    quiet "$jugi" add linked --agent codex --hourly --cwd "$work/link-to-spellings" --prompt 'Write a file.' \
        --env "PATH=$work/bin:/usr/bin:/bin" --permission workspace-write
    run linked
    text=$(fix_of linked)
    folder=$(edit_commands linked | sed -n 's/.*--add-extra-arg=--add-dir --add-extra-arg=\(.*\/\.git\)$/\1/p')
    (cd "$repo" && CODEX_HOME="$work/parse-codex" "$codex_bin" sandbox -c sandbox_mode=workspace-write \
        -c "sandbox_workspace_write.writable_roots=[\"$folder\"]" -- /usr/bin/touch "$repo/.git/written-by-linked") >/dev/null 2>&1
    if [ "$folder" = "$physical/.git" ] && [ -e "$repo/.git/written-by-linked" ]; then
        pass "10 linked: a job whose working folder a link leads to gets the commit step with the real path of its .git folder, and codex sandbox can write there with it"
    else
        fail "10 linked: the commit step names ${folder:-no folder}, and codex sandbox can write in .git with it: $([ -e "$repo/.git/written-by-linked" ] && echo yes || echo no). Text: $(home_relative "$text")"
    fi
fi

if [ -f "$work/trivial.json" ]; then
    command="$(run_folder trivial)/command.json"
    echo "Runs started $(home_relative "$(field "$command" executable)") with the environment of $(field "$command" shell)."
fi

if [ "$failures" -gt 0 ]; then
    echo "$failures check(s) failed. Output of the jugi commands:"
    sed "s|$HOME|~|g" "$work/output.log"
    exit 1
fi
echo "All checks passed."
