import Foundation
import OnlookSwitchCore
import SQLite3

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
        if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--api-fixture" {
            let endpoint = try APIEndpoint(address: CommandLine.arguments[2], key: "fake-local-123", localOnly: true)
            let models = try await endpoint.models()
            precondition(models.count == 1 && models[0].features == ["tools"])
            let fixture = try endpoint.install(model: models[0].id, under: URL(filePath: CommandLine.arguments[3]))
            print(try fixture.validated()[0].home.path)
            return
        }
        if CommandLine.arguments.dropFirst().first == "--benchmark" {
            try await runBenchmark()
            return
        }
        if CommandLine.arguments.dropFirst().first == "--check-bundled-codex" {
            // Keep this opt-in integration check away from the user's credential store.
            let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: root) }
            try Data("cli_auth_credentials_store = \"file\"\n[analytics]\nenabled = false\n".utf8)
                .write(to: root.appending(path: "config.toml"))
            let status = try await CodexStatus.read(home: root)
            precondition(status.quota == nil && status.login.contains("未登录"))
            print("Signed Codex CLI returned a logged-out account in an isolated home.")
            return
        }
        if CommandLine.arguments.dropFirst().first == "--inventory" {
            let profiles = try InstanceCatalog().load()
            print("Instances: \(profiles.count), selectable: \(profiles.filter { $0.unavailableReason == nil }.count), with quota: \(profiles.filter { $0.quota != nil }.count), with plan: \(profiles.filter { $0.planType != nil }.count)")
            for reason in Set(profiles.compactMap(\.unavailableReason)).sorted() {
                print("Unavailable: \(profiles.filter { $0.unavailableReason == reason }.count) · \(reason)")
            }
            return
        }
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
        try catalog.prefersActiveInstancesAndReadsLatestBoundAccountQuota()
        try catalog.keepsAnEmptyActiveRegistryAuthoritative()
        try catalog.rejectsAnUnpreparedAccountBinding()
        try catalog.indexedReadsKeepLatestAcrossIdentities()
        try await catalog.rechecksAliasAndProjectionChanges()
        try await catalog.rechecksDefaultBinding()
        try catalog.handlesIncompleteSQLiteAndBackups()

        let restart = OnlookRestartTests()
        try await restart.quitsOnlookAndLaunchesWithSelectedHome()
        try await restart.startsDirectlyWhenOnlookIsClosed()
        await restart.rejectsUnpreparedProfileBeforeQuitting()
        await restart.doesNotLaunchIfQuitTimesOut()
        await restart.rejectsMultipleOnlookProcesses()
        await restart.doesNotReplaceAnOnlookOpenedWhileWaiting()
        await restart.rechecksSelectionBeforeRelaunch()
        await restart.rejectsAChangedAccountBinding()
        try await checkOnlookAgents()
        try await checkCodexStatus()
        try checkAPIProvider()
        print("18 catalog/restart checks and both live-status check suites passed")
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
        expect(result.map(\.name) == ["默认实例", "A"])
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
        expect(result.count == 4)
        expect(result.allSatisfy { $0.unavailableReason != nil })
    }

    func prefersActiveInstancesAndReadsLatestBoundAccountQuota() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let stale = try fixture.profile("Legacy", authFile: true)
        let a = try fixture.profile("A", authFile: true, binding: "paid")
        let b = try fixture.profile("B", authFile: true, binding: "free")
        let c = try fixture.profile("C", authFile: true, binding: "missing")
        _ = try fixture.profile("default", authFile: true, folder: ".codex")
        try fixture.store([stale])
        try fixture.writeRegistry([a, b, c], followLocal: true)
        try fixture.writeDatabase("codex_accounts.sqlite", """
            CREATE TABLE account_index_state(singleton INTEGER, state TEXT);
            CREATE TABLE summaries(source INTEGER, position INTEGER, account_id TEXT, email TEXT, plan_type TEXT);
            INSERT INTO account_index_state VALUES(1, '{"complete":true,"source":1,"current_id":"paid"}');
            INSERT INTO summaries VALUES
              (0, 0, 'paid', 'old@example.test', 'free'),
              (1, 0, 'paid', 'a@example.test', 'plus'),
              (1, 1, 'free', 'b@example.test', 'free');
            """)
        try fixture.writeDatabase("codex-quota-history-v1.sqlite", """
            CREATE TABLE quota_samples(account_id TEXT, short_remaining INTEGER, weekly_remaining INTEGER, observed_at INTEGER);
            INSERT INTO quota_samples VALUES
              ('free', NULL, 0, 1700000001000),
              ('paid', 8, 6, 1700000000000),
              ('paid', 42, 64, 1700000002000),
              ('someone-else', 99, 99, 1700000003000);
            """)
        let catalog = InstanceCatalog(home: fixture.root, environment: ["CODEX_HOME": a["userDataDir"] as! String])
        let profiles = try catalog.load()
        expect(profiles.map(\.name) == ["默认实例", "A", "B", "C"])
        expect(profiles[0].home.lastPathComponent == ".codex")
        expect(profiles[1].unavailableReason == nil)
        expect(profiles[0].unavailableReason == nil)
        expect(profiles[0].planType == "plus")
        expect(profiles[0].accountEmail == "a@example.test")
        expect(profiles[0].quota == profiles[1].quota)
        expect(profiles[1].quota?.shortRemaining == 42)
        expect(profiles[1].quota?.longRemaining == 64)
        expect(profiles[1].quota?.observedAt == Date(timeIntervalSince1970: 1_700_000_002))
        expect(profiles[2].quota?.shortRemaining == nil)
        expect(profiles[2].quota?.longRemaining == 0)
        expect(profiles[3].quota == nil)
        try fixture.writeDatabase("codex-quota-history-v1.sqlite", """
            INSERT INTO quota_samples VALUES ('paid', 42, 0, 1700000004000);
            """)
        let refreshed = try catalog.load()
        expect(refreshed[1].quota?.shortRemaining == 0)
    }

    func keepsAnEmptyActiveRegistryAuthoritative() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let stale = try fixture.profile("Legacy", authFile: true)
        try fixture.store([stale])
        try fixture.writeRegistry([], followLocal: false)
        let profiles = try InstanceCatalog(home: fixture.root, environment: [:]).load()
        expect(profiles.map(\.id) == [CodexProfile.defaultID])
    }

    func rejectsAnUnpreparedAccountBinding() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let changed = try fixture.profile("Changed", authFile: true, binding: "new")
        let directory = URL(filePath: changed["userDataDir"] as! String)
        try Data(#"{"writer":"cockpit","account_id":"old"}"#.utf8)
            .write(to: directory.appending(path: ".cockpit_codex_auth.json"))
        try fixture.store([changed])
        let result = try InstanceCatalog(home: fixture.root, environment: [:]).load()
        expect(result[1].unavailableReason?.contains("绑定已变更") == true)
    }

    func indexedReadsKeepLatestAcrossIdentities() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.store([fixture.profile("A", authFile: true, binding: "  one  ")])
        try fixture.writeDatabase("codex_accounts.sqlite", """
            CREATE TABLE account_index_state(singleton INTEGER PRIMARY KEY, state TEXT);
            CREATE TABLE summaries(source INTEGER, position INTEGER, account_id TEXT, email TEXT, plan_type TEXT);
            INSERT INTO account_index_state VALUES(1, '{"complete":true,"source":1,"current_id":"other"}');
            INSERT INTO summaries VALUES (1,2,'one','later','plus'),(1,1,'one','first','plus'),(1,3,'other','default','team');
            """)
        try fixture.writeDatabase("codex-quota-history-v1.sqlite", """
            CREATE TABLE quota_samples(account_id TEXT, identity TEXT NOT NULL, observed_at INTEGER,
                                       short_remaining INTEGER, weekly_remaining INTEGER);
            CREATE INDEX quota_samples_observation ON quota_samples(account_id,identity,observed_at);
            INSERT INTO quota_samples VALUES ('one','a',2000,35,76),('one','z',1000,95,80),('other','x',5000,7,80);
            """)
        let catalog = InstanceCatalog(home: fixture.root, environment: [:])
        let rows = try catalog.load()
        expect(rows[0].accountEmail == "default" && rows[1].accountEmail == "first")
        expect(rows[1].quota?.shortRemaining == 35)
        try fixture.writeDatabase("codex-quota-history-v1.sqlite", "INSERT INTO quota_samples VALUES ('one','z',3000,101,-1);")
        let updated = try catalog.load()
        expect(updated[1].quota == nil) // Don't resurrect an older valid value.
    }

    @MainActor
    func rechecksAliasAndProjectionChanges() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let a = try fixture.profile("A", authFile: true)
        try fixture.store([a])
        let catalog = InstanceCatalog(home: fixture.root, environment: [:])
        let selected = try catalog.load()[1]
        let alias = fixture.root.appending(path: "Alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: selected.home)
        try fixture.store([a, ["id": "alias", "name": "Alias", "bindAccountId": "other", "userDataDir": alias.path]])
        let app = FakeLifecycle()
        let restart = OnlookRestart(lifecycle: app, catalog: catalog)
        await expectError(.profileUnavailable("此实例需要独立的 Codex 目录")) { try await restart.apply(selected) }
        try fixture.store([a, a])
        await expectError(.profileChanged) { try await restart.apply(selected) }
        expect(app.quits.isEmpty)
        try fixture.store([a])
        let marker = selected.home.appending(path: ".cockpit_codex_auth.json")
        await expectError(.profileUnavailable("账号绑定已变更，请先在 Cockpit 中启动该实例")) {
            try await restart.apply(selected) { phase in
                if phase == .quitting { try! Data(#"{"writer":"cockpit","account_id":"other"}"#.utf8).write(to: marker) }
            }
        }
        expect(app.quits == [42] && app.launchedHomes.isEmpty)
        try Data(repeating: 32, count: 65537).write(to: marker)
        let rows = try catalog.load()
        expect(rows[1].unavailableReason != nil)
    }

    @MainActor
    func rechecksDefaultBinding() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        _ = try fixture.profile("default", authFile: true, folder: ".codex")
        try fixture.writeRegistry([], followLocal: true)
        let file = fixture.root.appending(path: ".cockpit_tools/codex_accounts.json")
        try Data(#"{"accounts":[],"current_account_id":"a"}"#.utf8).write(to: file)
        let catalog = InstanceCatalog(home: fixture.root, environment: [:])
        let selected = try catalog.load()[0]
        try await catalog.checked(selected)
        try Data(#"{"accounts":[],"current_account_id":"b"}"#.utf8).write(to: file)
        let app = FakeLifecycle()
        await expectError(.profileChanged) { try await OnlookRestart(lifecycle: app, catalog: catalog).apply(selected) }
        expect(app.quits.isEmpty)
    }

    func handlesIncompleteSQLiteAndBackups() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.store([fixture.profile("A", authFile: true, binding: "legacy")])
        let root = fixture.root.appending(path: ".cockpit_tools")
        try Data("broken".utf8).write(to: root.appending(path: "codex_accounts.json"))
        try Data(#"{"accounts":[{"id":"legacy","email":"ok"}]}"#.utf8).write(to: root.appending(path: "codex_accounts.json.bak"))
        try fixture.writeDatabase("codex_accounts.sqlite", """
            CREATE TABLE account_index_state(singleton INTEGER, state TEXT);
            CREATE TABLE summaries(source INTEGER, position INTEGER, account_id TEXT, email TEXT, plan_type TEXT);
            INSERT INTO account_index_state VALUES(1, '{"complete":false,"source":1}');
            """)
        let rows = try InstanceCatalog(home: fixture.root, environment: [:]).load()
        expect(rows[1].accountEmail == "ok")
    }

    struct Fixture {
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

        func writeRegistry(_ profiles: [[String: Any]], followLocal: Bool) throws {
            let statements = profiles.enumerated().map { index, profile -> String in
                let id = profile["id"] as! String
                let name = profile["name"] as! String
                let directory = profile["userDataDir"] as! String
                let account = profile["bindAccountId"] as! String
                return """
                    INSERT INTO instance_profiles VALUES ('codex_instances.json', \(index), '\(id)', '\(directory)', '\(account)', '{"name":"\(name)"}');
                    """
            }
            try writeDatabase("instance_registry.sqlite", """
                PRAGMA user_version = 1;
                CREATE TABLE instance_registry(registry TEXT, active INTEGER, state TEXT);
                CREATE TABLE instance_profiles(registry TEXT, position INTEGER, instance_id TEXT, user_data_dir TEXT, account_id TEXT, profile TEXT);
                INSERT INTO instance_registry VALUES('codex_instances.json', 1, '{"defaults":{"followLocalAccount":\(followLocal)}}');
                \(statements.joined(separator: "\n"))
                """)
        }

        func writeDatabase(_ name: String, _ sql: String) throws {
            let dir = root.appending(path: ".cockpit_tools")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var db: OpaquePointer?
            defer { sqlite3_close(db) }
            expect(sqlite3_open(dir.appending(path: name).path, &db) == SQLITE_OK)
            expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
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

    func rejectsAChangedAccountBinding() async {
        let app = FakeLifecycle()
        let changed = CodexProfile(id: selection.id, name: selection.name, home: selection.home, accountID: "new")
        let controller = OnlookRestart(lifecycle: app, profiles: { [changed] })
        await expectError(SwitchError.profileChanged) {
            try await controller.apply(selection)
        }
        expect(app.quits.isEmpty)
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
