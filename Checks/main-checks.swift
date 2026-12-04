import Foundation
import OnlookSwitchCore

@MainActor
private func expectError(_ expected: SwitchError, _ operation: () async throws -> Int32) async {
    do {
        _ = try await operation()
        preconditionFailure("Expected \(expected)")
    } catch {
        expect((error as? SwitchError) == expected)
    }
}

private func expect(_ condition: @autoclosure () -> Bool, file: StaticString = #file, line: UInt = #line) {
    precondition(condition(), "Check failed", file: file, line: line)
}

@main
struct CheckRunner {
    @MainActor
    static func main() async throws {
        if CommandLine.arguments.count == 3 {
            try await launchServices(
                app: URL(filePath: CommandLine.arguments[1]),
                scratch: URL(filePath: CommandLine.arguments[2], directoryHint: .isDirectory)
            )
            return
        }
        let catalog = InstanceCatalogTests()
        try catalog.readsOnlyInstanceMetadataAndFilePresence()
        try catalog.obeysConfiguredCockpitDirectory()
        try catalog.rejectsSharedLocationsAndCredentialSymlinks()

        let restart = OnlookRestartTests()
        try await restart.quitsOnlookAndLaunchesWithSelectedHome()
        try await restart.startsDirectlyWhenOnlookIsClosed()
        await restart.rejectsUnpreparedProfileBeforeQuitting()
        await restart.doesNotLaunchIfQuitTimesOut()
        await restart.rejectsMultipleOnlookProcesses()
        await restart.doesNotReplaceAnOnlookOpenedWhileWaiting()
        await restart.rechecksSelectionBeforeRelaunch()
        print("10 checks passed")
    }

    @MainActor
    private static func launchServices(app: URL, scratch: URL) async throws {
        let identifier = "local.xigua.onlook-switch.fixture"
        let lifecycle = WorkspaceOnlook(bundleID: identifier, preferredAppURLs: [app])
        expect(lifecycle.runningProcessIDs().isEmpty)
        let a = CodexProfile(id: "A", name: "A", home: scratch.appending(path: "A", directoryHint: .isDirectory))
        let b = CodexProfile(id: "B", name: "B", home: scratch.appending(path: "B", directoryHint: .isDirectory))
        for profile in [a, b] {
            try FileManager.default.createDirectory(at: profile.home, withIntermediateDirectories: true)
        }
        defer {
            for pid in lifecycle.runningProcessIDs() {
                _ = lifecycle.requestQuit(processID: pid)
            }
        }
        let controller = OnlookRestart(lifecycle: lifecycle, profiles: { [a, b] })
        let firstPID = try await controller.apply(a)
        try await checkMarker(in: a.home, "started", expected: String(firstPID))
        let secondPID = try await controller.apply(b)
        expect(firstPID != secondPID)
        try await checkMarker(in: a.home, "normal-quit", expected: String(firstPID))
        try await checkMarker(in: b.home, "started", expected: String(secondPID))
        expect(lifecycle.runningProcessIDs() == [secondPID])
        print("LaunchServices launched distinct CODEX_HOME values and quit the first fixture normally.")
    }

    private static func checkMarker(in directory: URL, _ file: String, expected: String) async throws {
        let marker = directory.appending(path: file)
        for _ in 0..<40 {
            if let actual = try? String(contentsOf: marker, encoding: .utf8), actual == expected { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw CocoaError(.fileReadNoSuchFile)
    }
}

struct InstanceCatalogTests {
    func readsOnlyInstanceMetadataAndFilePresence() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let ready = try fixture.profile("B", authFile: true)
        let missing = try fixture.profile("C", authFile: false)
        let pool = try fixture.profile("Pool", authFile: true, binding: "__api_service__")
        let alias = try fixture.profile("Shared", authFile: true, folder: ".codex")
        try fixture.store([ready, missing, pool, alias])

        let profiles = try InstanceCatalog(home: fixture.root, environment: [:]).load()
        let byName = Dictionary(uniqueKeysWithValues: profiles.map { ($0.name, $0) })
        expect(byName["B"]?.unavailableReason == nil)
        expect(byName["B"]?.home.path == (ready["userDataDir"] as? String))
        expect(byName["C"]?.unavailableReason != nil)
        expect(byName["Pool"]?.unavailableReason != nil)
        expect(byName["Shared"]?.unavailableReason != nil)
    }

    func obeysConfiguredCockpitDirectory() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let ready = try fixture.profile("A", authFile: true)
        let configured = fixture.root.appending(path: "custom-data")
        try fixture.store([ready], in: configured)
        let preference = fixture.root.appending(path: ".cockpit_tools-data-root.json")
        try JSONEncoder().encode(configured.path).write(to: preference)
        let result = try InstanceCatalog(home: fixture.root, environment: [:]).load()
        expect(result.map(\.name) == ["A"])
    }

    func rejectsSharedLocationsAndCredentialSymlinks() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let first = try fixture.profile("A", authFile: true)
        let duplicate = try fixture.profile("Alias", authFile: true, folder: "A")
        let symlink = try fixture.profile("Link", authFile: false)
        if let target = first["userDataDir"] as? String, let link = symlink["userDataDir"] as? String {
            try FileManager.default.createSymbolicLink(
                atPath: link + "/auth.json", withDestinationPath: target + "/auth.json")
        }
        try fixture.store([first, duplicate, symlink])
        let result = try InstanceCatalog(home: fixture.root, environment: [:]).load()
        expect(result.count == 3)
        expect(result.allSatisfy { $0.unavailableReason != nil })
    }

    private struct Fixture {
        let root: URL
        init() throws {
            root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }

        func profile(_ name: String, authFile: Bool, binding: String = "bound", folder: String? = nil) throws -> [String: Any] {
            let url = root.appending(path: folder ?? name, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            if authFile { try Data("unreadable as JSON".utf8).write(to: url.appending(path: "auth.json")) }
            return ["id": name, "name": name, "userDataDir": url.path, "bindAccountId": binding]
        }

        func store(_ profiles: [[String: Any]], in override: URL? = nil) throws {
            let folder = override ?? root.appending(path: ".cockpit_tools")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: ["instances": profiles])
                .write(to: folder.appending(path: "codex_instances.json"))
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }
}

@MainActor
struct OnlookRestartTests {
    private let selection = CodexProfile(id: "B", name: "B", home: URL(filePath: "/fixtures/B"))

    func quitsOnlookAndLaunchesWithSelectedHome() async throws {
        let app = FakeLifecycle()
        let controller = OnlookRestart(lifecycle: app, profiles: { [selection] })
        var phases: [SwitchPhase] = []
        let pid = try await controller.apply(selection) { phases.append($0) }

        expect(app.quits == [42])
        expect(app.launchedHomes == [selection.home])
        expect(pid == 99)
        expect(phases == [.quitting, .opening])
    }

    func startsDirectlyWhenOnlookIsClosed() async throws {
        let app = FakeLifecycle()
        app.running = []
        let controller = OnlookRestart(lifecycle: app, profiles: { [selection] })
        _ = try await controller.apply(selection)
        expect(app.quits.isEmpty)
        expect(app.launchedHomes == [selection.home])
    }

    func rejectsUnpreparedProfileBeforeQuitting() async {
        let app = FakeLifecycle()
        let unprepared = CodexProfile(id: "B", name: "B", home: selection.home, unavailableReason: "unprepared")
        let controller = OnlookRestart(lifecycle: app, profiles: { [unprepared] })
        await expectError(SwitchError.profileUnavailable("unprepared")) {
            try await controller.apply(selection)
        }
        expect(app.quits.isEmpty)
        expect(app.launchedHomes.isEmpty)
    }

    func doesNotLaunchIfQuitTimesOut() async {
        let app = FakeLifecycle()
        app.exitOnQuit = false
        let controller = OnlookRestart(lifecycle: app, profiles: { [selection] }, timeout: .milliseconds(8), interval: .milliseconds(2))
        await expectError(SwitchError.quitTimedOut) {
            try await controller.apply(selection)
        }
        expect(app.quits == [42])
        expect(app.launchedHomes.isEmpty)
    }

    func leavesMultipleOnlooksAlone() async {
        let app = FakeLifecycle()
        app.running = [42, 77]
        let controller = OnlookRestart(lifecycle: app, profiles: { [selection] })
        await expectError(SwitchError.moreThanOneOnlook) {
            try await controller.apply(selection)
        }
        expect(app.quits.isEmpty)
    }

    func rejectsMultipleOnlookProcesses() async {
        let app = FakeLifecycle()
        app.running = [42, 43]
        let controller = OnlookRestart(lifecycle: app, profiles: { [selection] })
        await expectError(SwitchError.moreThanOneOnlook) {
            try await controller.apply(selection)
        }
        expect(app.quits.isEmpty)
    }

    func doesNotReplaceAnOnlookOpenedWhileWaiting() async {
        let app = FakeLifecycle()
        app.otherLaunch = 77
        let controller = OnlookRestart(lifecycle: app, profiles: { [selection] })
        await expectError(SwitchError.anotherLaunch) {
            try await controller.apply(selection)
        }
        expect(app.launchedHomes.isEmpty)
    }

    func rechecksSelectionBeforeRelaunch() async {
        let app = FakeLifecycle()
        let controller = OnlookRestart(lifecycle: app, profiles: { app.running.isEmpty ? [] : [selection] })
        await expectError(SwitchError.profileChanged) {
            try await controller.apply(selection)
        }
        expect(app.quits == [42])
        expect(app.launchedHomes.isEmpty)
    }
}

@MainActor
private final class FakeLifecycle: OnlookLifecycle {
    var running: [Int32] = [42]
    var exitOnQuit = true
    var otherLaunch: Int32?
    var quits: [Int32] = []
    var launchedHomes: [URL] = []

    func applicationURL() -> URL? { URL(filePath: "/fixtures/Onlook.app") }
    func runningProcessIDs() -> [Int32] { running }

    func requestQuit(processID: Int32) -> Bool {
        quits.append(processID)
        if exitOnQuit { running = otherLaunch.map { [$0] } ?? [] }
        return true
    }

    func launch(application: URL, codexHome: URL) async throws -> Int32 {
        launchedHomes.append(codexHome)
        running = [99]
        return 99
    }
}
