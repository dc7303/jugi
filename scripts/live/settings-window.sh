#!/bin/sh
# Live checks for the Settings window of the running menu bar app: it opens centered, grows and shrinks when a line
# appears or goes while it is open, keeps its width and top edge as it does, and stays one window when Settings… is
# chosen again. Only the running app opens this window, so the unit tests and JugiMenu --render cannot check it. The
# script builds a release copy of this checkout's package in a temporary folder, with a trigger added to the copy only.
# In the copy, the window is fully transparent, ignores the mouse, and never becomes key, and the app is not activated,
# so the window does not show and nothing takes the focus. A second after launch, the trigger opens the window, changes
# what it shows, notes the window's frame after each change, and quits the app. The app runs with --state-file, whose
# aid stands in for macOS's notifications and login items, against a fresh temporary home, with a user home of its own
# in CFFIXED_USER_HOME, so it never changes ~/.jugi, ~/Library/LaunchAgents, or the app's files in
# ~/Library/Application Support. Its menu bar icon shows for about ten seconds.
set -u

root=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d)
app=""
cleanup() {
    [ -n "$app" ] && kill "$app" 2>/dev/null
    wait
    rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP
copy="$work/copy"
report="$work/frames.txt"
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

# Usage: replace_once <file in the copy> <text> <new text>
replace_once() {
    perl -0777 -pi -e 'BEGIN { ($from, $to) = splice @ARGV, 0, 2 } $n = s/\Q$from\E/$to/g; END { exit($n == 1 ? 0 : 1) }' \
        "$2" "$3" "$copy/$1"
}

mkdir -p "$copy" "$work/home" "$work/user/Library/LaunchAgents" "$work/user/Library/Application Support/io.github.dc7303.jugi.menu"
cp -R "$root/Package.swift" "$root/Package.resolved" "$root/Sources" "$root/Tests" "$copy/"
if ! replace_once Sources/JugiMenu/App/JugiMenuApp.swift \
    '    func applicationDidFinishLaunching(_ notification: Notification) {
' '    func applicationDidFinishLaunching(_ notification: Notification) {
        SettingsWindowCheck.start(model: model)
' || ! replace_once Sources/JugiMenu/App/SettingsWindow.swift \
    '        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
' '        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderFrontRegardless()
        model.readSwitches()
        model.reload()
'; then
    echo "FAIL the trigger fits the app's code: JugiMenuApp.swift or SettingsWindow.swift changed where it goes"
    exit 1
fi
cat >"$copy/Sources/JugiMenu/App/SettingsWindowCheck.swift" <<'EOF'
import AppKit
import JugiMenuCore

@MainActor
enum SettingsWindowCheck {
    static var report = ""

    static func start(model: AppModel) {
        guard let path = ProcessInfo.processInfo.environment["JUGI_SETTINGS_CHECK"] else { return }
        let steps: [(String, () -> Void)] = [
            ("open", { model.openSettings() }),
            ("notice_gone", { model.chooseTerminal(nil) }),
            ("red_line", { model.banner = Banner("macOS did not let jugi open at login: Operation not permitted", about: .openAtLogin) }),
            ("red_line_gone", { model.banner = nil }),
            ("note", { model.loginStatus = .requiresApproval }),
            ("note_gone", { model.loginStatus = .notRegistered }),
            ("open_again", { model.openSettings() }),
        ]
        for (index, (name, step)) in steps.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1 + Double(index)) {
                step()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    let windows = NSApp.windows.filter { $0.title == "jugi Settings" && $0.isVisible }
                    let frame = windows.first?.frame ?? .zero
                    let screen = windows.first?.screen?.visibleFrame ?? .zero
                    report += "\(name) \(windows.count) \(frame.minX) \(frame.minY) \(frame.width) \(frame.height) "
                        + "\(screen.minX) \(screen.minY) \(screen.width) \(screen.height)\n"
                    try? report.write(toFile: path, atomically: true, encoding: .utf8)
                    if index == steps.count - 1 { NSApp.terminate(nil) }
                }
            }
        }
    }
}
EOF

if swift build --package-path "$copy" -c release --product JugiMenu >"$work/build.log" 2>&1; then
    echo "PASS release build of the copy with the trigger"
else
    echo "FAIL release build of the copy with the trigger"
    cat "$work/build.log"
    exit 1
fi
menu="$(swift build --package-path "$copy" -c release --show-bin-path)/JugiMenu"

printf 'com.example.not-a-terminal\nGone Terminal\n' \
    >"$work/user/Library/Application Support/io.github.dc7303.jugi.menu/terminal-app"
JUGI_HOME="$work/home" CFFIXED_USER_HOME="$work/user" JUGI_SETTINGS_CHECK="$report" \
    "$menu" --state-file "$work/state.json" </dev/null >"$work/app.log" 2>&1 &
app=$!
waited=0
while kill -0 "$app" 2>/dev/null && [ "$waited" -lt 600 ]; do
    sleep 0.1
    waited=$((waited + 1))
done
kill "$app" 2>/dev/null
wait "$app"
status=$?
app=""

fields=$(awk '{
    printf "%s_windows=%s; %s_width=%s; %s_height=%s; %s_top=%s; %s_middle_x=%s; %s_middle_y=%s; %s_screen_middle_x=%s; %s_screen_middle_y=%s; ",
        $1, $2, $1, $5, $1, $6, $1, $4 + $6, $1, $3 + $5 / 2, $1, $4 + $6 / 2, $1, $7 + $9 / 2, $1, $8 + $10 / 2
}' "$report" 2>/dev/null)

holds() {
    awk "BEGIN { $fields exit !($1) }"
}

check "the app opens the Settings window, goes on running, and quits on its own" sh -c \
    '[ "$1" = 0 ] && [ "$(awk "END { print NR }" "$2")" = 7 ]' - "$status" "$report"
check "the window opens centered across the screen, above its middle" holds \
    "open_windows == 1 && open_middle_x - open_screen_middle_x <= 1 && open_screen_middle_x - open_middle_x <= 1 &&
        open_middle_y > open_screen_middle_y"
check "the window gets shorter when the grey notice about a terminal app goes" holds \
    "open_windows == 1 && notice_gone_windows == 1 && notice_gone_height > 0 && notice_gone_height < open_height"
check "a red problem line makes the window taller, and the window gets its height back when the line goes" holds \
    "red_line_windows == 1 && red_line_gone_windows == 1 && notice_gone_windows == 1 && red_line_height > notice_gone_height &&
        red_line_gone_height - notice_gone_height <= 1 && notice_gone_height - red_line_gone_height <= 1"
check "the login note makes the window taller, and the window gets its height back when the note goes" holds \
    "note_windows == 1 && note_gone_windows == 1 && notice_gone_windows == 1 && note_height > notice_gone_height &&
        note_gone_height - notice_gone_height <= 1 && notice_gone_height - note_gone_height <= 1"
check "the window keeps its width and its top edge while it grows and shrinks" holds \
    "open_windows == 1 && open_width > 0 && notice_gone_width == open_width && red_line_width == open_width &&
        note_width == open_width && notice_gone_top == open_top && red_line_top == open_top && red_line_gone_top == open_top &&
        note_top == open_top && note_gone_top == open_top"
check "Settings… again brings the same window to the front, and the app has one Settings window" holds \
    "open_again_windows == 1 && note_gone_windows == 1 && open_again_height == note_gone_height && open_again_top == note_gone_top"
check "no JugiMenu process that the script started is alive" sh -c '! pgrep -f -- "--state-file $1" >/dev/null' - "$work/state.json"

echo "Heights after each step: $(awk '{ printf "%s%s %s", (NR > 1 ? ", " : ""), $1, $6 }' "$report" 2>/dev/null)"
[ "$failures" = 0 ] || {
    echo "The app exited with status $status. What it wrote after each step: the step, the number of Settings windows, the"
    echo "window's x, y, width, and height, and the screen's visible x, y, width, and height:"
    cat "$report" 2>/dev/null
    echo "Its output:"
    cat "$work/app.log"
    exit 1
}
