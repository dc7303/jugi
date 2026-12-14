#!/bin/zsh
# Times the release `jugi run <job> --dry-run` for a Codex job, which does everything a run does before the agent
# starts, and fails when the median exceeds 3 s. Also times its two slow steps alone, the login shell and the agent's
# login check, so the report can say which one costs the most. Makes no model call. Runs against a fresh temporary
# JUGI_HOME, so it never touches ~/.jugi.
set -u
zmodload zsh/datetime

root=${0:A:h:h:h}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export JUGI_HOME=$work/home
umask 077

swift build --package-path "$root" -c release --product jugi >"$work/build.log" 2>&1 || { cat "$work/build.log"; echo "FAIL release build"; exit 1 }
jugi=$(swift build --package-path "$root" -c release --show-bin-path)/jugi

"$jugi" add perf --agent codex --hourly --cwd "$work" --effort low --prompt "Benchmark job." >/dev/null || { echo "FAIL add"; exit 1 }
"$jugi" run perf --dry-run --json >"$work/command.json" 2>"$work/dry.err" || { cat "$work/dry.err"; echo "FAIL the dry run does not start the agent"; exit 1 }
executable=$(plutil -extract executable raw -o - "$work/command.json")
mode=$(plutil -extract shell raw -o - "$work/command.json")
shell=${mode%% *}
echo "Job: agent codex, effort low. The dry run starts ${executable/#$HOME/"~"} with the environment of $mode."
echo "Machine: $(sysctl -n hw.ncpu) cores, load averages $(sysctl -n vm.loadavg | tr -d '{}' | xargs)."

time_ms() {
    local start=$EPOCHREALTIME
    "$@" >"$work/out.txt" 2>"$work/err.txt"
    local code=$?
    printf -v elapsed '%.0f' $(( (EPOCHREALTIME - start) * 1000 ))
    return $code
}

summary() {
    local sorted=(${(on)@})
    echo "median ${sorted[3]} ms, range ${sorted[1]} to ${sorted[5]} ms"
}

# The same base environment and folder jugi gives the shell, with the shell's output thrown away.
shell_alone() {
    (cd ~ && env -i HOME="$HOME" USER="$USER" LOGNAME="$USER" SHELL="$shell" TMPDIR="$(getconf DARWIN_USER_TEMP_DIR)" \
        PATH=/usr/bin:/bin:/usr/sbin:/sbin ${SSH_AUTH_SOCK:+SSH_AUTH_SOCK=$SSH_AUTH_SOCK} \
        ${=mode} -c '/usr/bin/env -0 >/dev/null' </dev/null)
}

# The login check says how Codex is logged in, so its output goes nowhere.
login_alone() {
    (cd "$work" && "$executable" login status >/dev/null 2>&1 </dev/null)
}

# One untimed run of each first, so the first sample does not pay for loading a freshly built binary.
"$jugi" run perf --dry-run >/dev/null 2>&1
shell_alone >/dev/null 2>&1
login_alone

failures=0
samples=()
shells=()
logins=()
floor=()
for i in {1..5}; do
    time_ms "$jugi" run perf --dry-run
    code=$?
    samples+=$elapsed
    if (( code == 0 )) && [[ $(sed -n 1p "$work/out.txt") == "Would run in $work:" ]] && [[ $(sed -n 2p "$work/out.txt") == "$executable "* ]]; then
        echo "PASS sample $i: $elapsed ms, exit 0, printed the command"
    else
        echo "FAIL sample $i: $elapsed ms, exit $code"
        cat "$work/err.txt"
        failures=$(( failures + 1 ))
    fi
    time_ms shell_alone
    shells+=$elapsed
    time_ms login_alone
    logins+=$elapsed
    JUGI_HOME=$work/empty time_ms "$jugi" list
    floor+=$elapsed
done

echo "jugi run --dry-run: samples ${samples[*]} ms; $(summary $samples)."
echo "Login shell alone ($mode): samples ${shells[*]} ms; $(summary $shells)."
echo "Login check alone (codex login status): samples ${logins[*]} ms; $(summary $logins)."
echo "jugi list on an empty home (process start floor): samples ${floor[*]} ms; $(summary $floor)."
median=${${(on)samples}[3]}
largest="" largest_ms=-1
for name ms in "login shell" ${${(on)shells}[3]} "login check" ${${(on)logins}[3]} "process start" ${${(on)floor}[3]}; do
    if (( ms > largest_ms )); then
        largest=$name largest_ms=$ms
    fi
done
echo "The largest step is the $largest, with a median of $largest_ms ms of the dry run's $median ms."
if (( median > 3000 )); then
    echo "FAIL median $median ms exceeds 3000 ms"
    failures=$(( failures + 1 ))
else
    echo "PASS median $median ms is within 3000 ms"
fi
(( failures == 0 ))
