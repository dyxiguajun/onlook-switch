#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/onlook-switch-check.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT HUP INT TERM
bundle="$scratch/Onlook Launch Fixture.app"
mkdir -p "$bundle/Contents/MacOS"

cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>local.xigua.onlook-switch.fixture</string>
    <key>CFBundleName</key><string>Onlook Launch Fixture</string>
    <key>CFBundleExecutable</key><string>Fixture</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST

cat > "$scratch/Fixture.swift" <<'SWIFT'
import AppKit

@main
@MainActor
final class Fixture: NSObject, NSApplicationDelegate {
    static func main() {
        let delegate = Fixture()
        let app = NSApplication.shared
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        write("started")
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        write("normal-quit")
        return .terminateNow
    }

    private func write(_ file: String) {
        guard let home = ProcessInfo.processInfo.environment["CODEX_HOME"] else { return }
        let url = URL(filePath: home).appending(path: file)
        try? String(ProcessInfo.processInfo.processIdentifier).write(to: url, atomically: true, encoding: .utf8)
    }
}
SWIFT

swiftc -parse-as-library "$scratch/Fixture.swift" -o "$bundle/Contents/MacOS/Fixture"
/usr/bin/codesign --force --sign - "$bundle"
swift run OnlookSwitchChecks "$bundle" "$scratch"
