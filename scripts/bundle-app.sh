#!/bin/sh
# Builds the release binaries and assembles Jugi.app with the menu bar app and the jugi command side by side in
# Contents/MacOS, because the app starts runs with the jugi next to its own executable. The app icon is icon/Jugi.icns,
# which icon/generate.sh makes.
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
out=${1:-$root/.build}
log=$(mktemp)
trap 'rm -f "$log"' EXIT

if ! swift build --package-path "$root" -c release --product jugi >"$log" 2>&1 ||
    ! swift build --package-path "$root" -c release --product JugiMenu >>"$log" 2>&1; then
    cat "$log"
    exit 1
fi
bin=$(swift build --package-path "$root" -c release --show-bin-path)
version=$("$bin/jugi" --version)

mkdir -p "$out"
app="$(cd "$out" && pwd)/Jugi.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/JugiMenu" "$bin/jugi" "$app/Contents/MacOS/"
cp "$root/icon/Jugi.icns" "$app/Contents/Resources/"
cat >"$app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleExecutable</key>
	<string>JugiMenu</string>
	<key>CFBundleIconFile</key>
	<string>Jugi</string>
	<key>CFBundleIdentifier</key>
	<string>io.github.dc7303.jugi.menu</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>Jugi</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>$version</string>
	<key>CFBundleVersion</key>
	<string>$version</string>
	<key>LSMinimumSystemVersion</key>
	<string>14.0</string>
	<key>LSUIElement</key>
	<true/>
</dict>
</plist>
EOF
codesign --force --sign - "$app/Contents/MacOS/jugi" >"$log" 2>&1 && codesign --force --sign - "$app" >>"$log" 2>&1 || {
    cat "$log"
    exit 1
}
echo "$app"
