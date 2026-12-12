import Foundation
import OnlookSwitchCore
import SQLite3

// No app launch, user profiles, network or credentials. Exercise both validations.
@MainActor
private final class BenchmarkLifecycle: OnlookLifecycle {
    func applicationURL() -> URL? { URL(filePath: "/fixture/Onlook.app") }
    func runningProcessIDs() -> [Int32] { [] }
    func requestQuit(processID: Int32) -> Bool { preconditionFailure() }
    func launch(application: URL, codexHome: URL) async throws -> Int32 { 42 }
}

@MainActor
func runBenchmark() async throws {
    print("SQLite \(String(cString: sqlite3_libversion())); 3 warmups + 31 samples per path, milliseconds")
    print("custom,accounts,samples_per_binding,path,first,p50,p95")
    for (count, accounts, depth) in [(4, 8, 48), (24, 100, 720), (128, 128, 720), (4, 10_000, 48)] {
        let fixture = try InstanceCatalogTests.Fixture()
        defer { fixture.remove() }
        let homes = try (0..<count).reversed().map { n in
            let profile = try fixture.profile("Agent \(n)", authFile: true, binding: "a\(n)")
            let url = URL(filePath: profile["userDataDir"] as! String, directoryHint: .isDirectory)
            try Data("{\"writer\":\"cockpit\",\"account_id\":\"a\(n)\"}".utf8)
                .write(to: url.appending(path: ".cockpit_codex_auth.json"))
            return profile
        }
        _ = try fixture.profile("default", authFile: true, folder: ".codex")
        try fixture.writeRegistry(homes, followLocal: true)
        try fixture.writeDatabase("instance_registry.sqlite", """
            CREATE UNIQUE INDEX positions ON instance_profiles(registry, position);
            CREATE INDEX profile_id ON instance_profiles(registry, instance_id);
            """)
        try fixture.writeDatabase("codex_accounts.sqlite", """
            CREATE TABLE account_index_state(singleton INTEGER PRIMARY KEY, state TEXT);
            CREATE TABLE summaries(source INTEGER, position INTEGER, account_id TEXT, email TEXT, plan_type TEXT,
                                   PRIMARY KEY(source,position));
            CREATE INDEX summary_by_id ON summaries(source,account_id);
            INSERT INTO account_index_state VALUES(1, '{"complete":true,"source":1,"current_id":"a0"}');
            WITH RECURSIVE seq(n) AS (VALUES(0) UNION ALL SELECT n+1 FROM seq WHERE n+1 < \(accounts))
            INSERT INTO summaries SELECT 1,n,'a'||n,'user'||n||'@example.test','plus' FROM seq;
            """)
        try fixture.writeDatabase("codex-quota-history-v1.sqlite", """
            CREATE TABLE quota_samples(account_id TEXT, identity TEXT, minute INTEGER, observed_at INTEGER,
                 short_remaining INTEGER, weekly_remaining INTEGER, PRIMARY KEY(account_id,identity,minute));
            CREATE INDEX quota_samples_observation ON quota_samples(account_id,identity,observed_at);
            CREATE INDEX quota_samples_expiry ON quota_samples(observed_at);
            WITH RECURSIVE ids(i) AS (VALUES(0) UNION ALL SELECT i+1 FROM ids WHERE i+1 < \(count)),
                times(t) AS (VALUES(0) UNION ALL SELECT t+1 FROM times WHERE t+1 < \(depth))
            INSERT INTO quota_samples SELECT 'a'||i,printf('%064x',i),t,1700000000000 + 60000*t,
                (i+t)%101,73 FROM times CROSS JOIN ids;
            """)
        let catalog = InstanceCatalog(home: fixture.root, environment: [:])
        let clock = ContinuousClock()
        func measure(_ name: String, _ work: () async throws -> Void) async throws {
            var times = [Double]()
            for _ in 0..<34 {
                let elapsed = try await clock.measure { try await work() }.components
                times.append(Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15)
            }
            let warm = times.dropFirst(3).sorted()
            let stats = [times[0], warm[15], warm[29]].map { String(format: "%.4f", $0) }
            print("\(count),\(accounts),\(depth),\(name)," + stats.joined(separator: ","))
        }
        try await measure("catalog") {
            let rows = try catalog.load()
            precondition(rows.count == count + 1 && rows[0].quota == rows[1].quota)
            for n in 0..<count {
                let row = rows[n + 1]
                precondition(row.name == "Agent \(n)" && row.unavailableReason == nil)
                precondition(row.accountEmail == "user\(n)@example.test" && row.planType == "plus")
                precondition(row.quota?.longRemaining == 73 && row.quota?.shortRemaining == (n + depth - 1) % 101)
            }
        }
        let selected = try catalog.load().last!
        let restart = OnlookRestart(lifecycle: BenchmarkLifecycle(), profiles: catalog.load)
        try await measure("switch-guards") {
            let pid = try await restart.apply(selected)
            precondition(pid == 42)
        }
    }
}
