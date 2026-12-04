#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
output="${1:-"$PWD/dist"}"
mkdir -p "$output"
output="$(cd "$output" && pwd)"
bin_dir="$(swift build --configuration release --show-bin-path)"
swift build --configuration release

staging="$(mktemp -d "${TMPDIR:-/tmp}/onlook-switch-package.XXXXXX")"
trap 'rm -rf "$staging"' EXIT HUP INT TERM
bundle="$staging/Onlook 账号切换.app"
mkdir -p "$bundle/Contents/MacOS"
install -m 755 "$bin_dir/OnlookSwitch" "$bundle/Contents/MacOS/OnlookSwitch"
install -m 644 Sources/OnlookSwitchApp/Info.plist "$bundle/Contents/Info.plist"
/usr/bin/codesign --force --sign - "$bundle"
/usr/bin/codesign --verify --strict "$bundle"
/usr/bin/ditto -c -k --keepParent "$bundle" "$staging/OnlookSwitch-macOS.zip"
/usr/bin/ditto "$bundle" "$output/Onlook 账号切换.app"
mv "$staging/OnlookSwitch-macOS.zip" "$output/OnlookSwitch-macOS.zip"
/usr/bin/shasum -a 256 "$output/OnlookSwitch-macOS.zip"
