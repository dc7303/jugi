#!/bin/sh
# Builds Jugi.app with bundle-app.sh and installs it in /Applications, or in the folder given, in place of the app there.
# The menu bar app that runs from that folder gets SIGTERM, which the app handles as Quit jugi. lsof finds that app by
# the path of its executable, because the arguments of a process can name any path. launchd starts the jugi in the app
# every minute, so two renames swap the apps, and the folder lacks Jugi.app only between them.
set -eu

usage() {
    echo "usage: scripts/install.sh [--no-open] [folder]" >&2
    exit 64
}

open=yes
if [ "${1-}" = --no-open ]; then
    open=no
    shift
fi
[ $# -le 1 ] || usage
case ${1-} in -*) usage ;; esac

toolchain=$(xcrun swift --version 2>&1) || true
case $toolchain in
*"Swift version "[6-9].* | *"Swift version "[1-9][0-9].*) ;;
*)
    printf '%s\n' "$toolchain" >&2
    echo "jugi needs Swift 6.0 or later, which comes with Xcode 16 or later and with the Command Line Tools for Xcode 16 or later. To install the Command Line Tools, run xcode-select --install, then run this script again." >&2
    exit 1
    ;;
esac

root=$(cd "$(dirname "$0")/.." && pwd)
folder=${1:-/Applications}
mkdir -p "$folder"
folder=$(cd "$folder" && pwd -P)
app=$folder/Jugi.app
new=$folder/.Jugi.app.new
old=$folder/.Jugi.app.old

echo "Building jugi. This takes a few minutes."
if ! built=$("$root/scripts/bundle-app.sh" "$root/.build/staging"); then
    printf '%s\n' "$built"
    echo "The build failed, so $app is as it was." >&2
    exit 1
fi
rm -rf "$new" "$old"
trap 'rm -rf "$new"' EXIT
mv "$built" "$new"

menu_pids() {
    lsof -a -c JugiMenu -d txt -Fpn 2>/dev/null | while IFS= read -r line; do
        case $line in
        p*) pid=${line#p} ;;
        "n$app/Contents/MacOS/JugiMenu") echo "$pid" ;;
        esac
    done
}
pids=$(menu_pids)
if [ -n "$pids" ]; then
    echo "Quitting the jugi menu bar app."
    kill -TERM $pids 2>/dev/null || true
    waited=0
    while [ -n "$(menu_pids)" ]; do
        if [ $waited -eq 10 ]; then
            echo "The jugi menu bar app did not quit within 10 seconds. Choose Quit jugi in its menu, then run this script again." >&2
            exit 1
        fi
        sleep 1
        waited=$((waited + 1))
    done
fi

if [ -e "$app" ]; then
    mv "$app" "$old"
fi
mv "$new" "$app" || {
    mv "$old" "$app"
    exit 1
}
rm -rf "$old"

if [ $open = yes ]; then
    open "$app"
fi

bin=$app/Contents/MacOS
line="export PATH=\"\$PATH:$bin\""
case ${SHELL-} in
*/zsh)
    rc=${ZDOTDIR:-$HOME}/.zshrc
    if ! grep -qsF "$bin" "$rc"; then
        if [ -s "$rc" ] && [ -n "$(tail -c 1 "$rc")" ]; then
            echo >>"$rc"
        fi
        printf '%s\n' "$line" >>"$rc"
        echo "Added $bin to PATH in $rc. Open a new Terminal window to use the jugi command."
    fi
    ;;
*)
    printf 'To use the jugi command, add this line to the startup file of your shell:\n%s\n' "$line"
    ;;
esac

echo "Installed jugi $("$bin/jugi" --version) in $app."
scheduler=$("$bin/jugi" scheduler status 2>&1) || true
case $(printf '%s\n' "$scheduler" | sed -n '1s/^Scheduler *//p') in
on) echo "Automatic runs are on." ;;
off) echo "Automatic runs are off. To turn them on, click the jugi icon in the menu bar and click Turn on, or run jugi scheduler on." ;;
*) printf 'Automatic runs are not working. jugi scheduler status says:\n%s\n' "$scheduler" ;;
esac
