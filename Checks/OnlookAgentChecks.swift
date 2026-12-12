import Darwin
import Foundation
import OnlookSwitchCore

// Only inspect this test process's own children. Each fixture is a copy of /bin/cat
// blocked on an empty pipe, holding a synthetic, zero-byte file on stdout.
func checkOnlookAgents() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    guard let raw = realpath(root.path, nil) else { throw CocoaError(.fileReadUnknown) }
    let home = URL(filePath: String(cString: raw), directoryHint: .isDirectory)
    free(raw)
    let app = home.appending(path: "Applications/Onlook.app")
    let sdk = app.appending(path: "Contents/Resources/app.asar.unpacked/node_modules/@anthropic-ai/claude-agent-sdk-darwin-arm64/claude")
    let codex = home.appending(path: "Library/Caches/onlook-studio/codex-0.171.0/vendor/aarch64-apple-darwin/bin/codex")
    let a = CodexProfile(id: "a", name: "Same", home: root.appending(path: "A"))
    let b = CodexProfile(id: "b", name: "Same", home: root.appending(path: "B"))
    for profile in [a, b] { try fm.createDirectory(at: profile.home, withIntermediateDirectories: true) }
    let db = a.home.appending(path: "state_5.sqlite")
    try Data().write(to: db)
    func observe(_ profiles: [CodexProfile]) -> OnlookAgents {
        OnlookAgents.inspect(parent: getpid(), app: app, home: home, profiles: profiles)
    }
    func withChild(_ path: URL, _ checks: () throws -> Void) throws {
        try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: URL(filePath: "/bin/cat"), to: path)
        let child = Process(), input = Pipe()
        let output = try FileHandle(forWritingTo: db)
        defer { try? output.close() }
        child.environment = [:]
        child.currentDirectoryURL = root
        child.executableURL = path
        child.standardInput = input
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        try child.run()
        defer {
            try? input.fileHandleForWriting.close()
            child.waitUntilExit()
        }
        try checks()
    }
    precondition(observe([a]).profileID == nil)
    try withChild(home.appending(path: "unrelated/bin/codex")) {
        precondition(!observe([a]).summary.contains("Codex"))
    }
    try withChild(codex) {
        let observed = observe([b, a])
        precondition(observed.profileID == "a" && observed.summary.contains("Codex"))
        precondition(observe([b]).profileID == nil)
        precondition(observe([a, a]).profileID == nil)
        precondition(observe([CodexProfile(id: "b", name: "other", home: a.home, unavailableReason: "unavailable")]).profileID == nil)
        try fm.createSymbolicLink(at: b.home.appending(path: "state_5.sqlite"), withDestinationURL: db)
        precondition(observe([b]).profileID == nil && observe([a, b]).profileID == nil)
        try withChild(sdk) {
            let both = observe([a])
            precondition(both.profileID == nil && both.summary.contains("Claude") && both.summary.contains("Codex"))
        }
        try fm.linkItem(at: db, to: b.home.appending(path: "alias"))
        precondition(observe([a]).profileID == nil)
    }
}
