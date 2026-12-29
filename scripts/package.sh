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
icons="$staging/AppIcon.iconset"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources" "$icons"
# The 32, 256 and 512 pixel rasters each appear twice in an iconset.
for size in 16 32 64 128 256 512 1024; do
    /usr/bin/sips -z "$size" "$size" Artwork/AppIcon.png --out "$staging/$size.png" >/dev/null
done
for size in 16 32 128 256 512; do
    cp "$staging/$size.png" "$icons/icon_${size}x${size}.png"
    cp "$staging/$((size * 2)).png" "$icons/icon_${size}x${size}@2x.png"
done
/usr/bin/iconutil -c icns "$icons" -o "$bundle/Contents/Resources/AppIcon.icns"
install -m 755 "$bin_dir/OnlookSwitch" "$bundle/Contents/MacOS/OnlookSwitch"
/usr/bin/strip -S -x "$bundle/Contents/MacOS/OnlookSwitch"
install -m 644 LICENSE "$bundle/Contents/Resources/LICENSE"
install -m 644 Sources/OnlookSwitchApp/Info.plist "$bundle/Contents/Info.plist"
/usr/bin/codesign --force --sign - "$bundle"
/usr/bin/codesign --verify --strict "$bundle"
/usr/bin/ditto -c -k --norsrc --noextattr --keepParent "$bundle" "$staging/OnlookSwitch-macOS.zip"
/usr/bin/ditto "$bundle" "$output/Onlook 账号切换.app"
mv "$staging/OnlookSwitch-macOS.zip" "$output/OnlookSwitch-macOS.zip"
/usr/bin/shasum -a 256 "$output/OnlookSwitch-macOS.zip"
