import Foundation
import SQLite3

struct CockpitInstanceRegistry: Decodable {
    let instances: [Instance]
    var defaultSettings: DefaultSettings? = nil

    struct Instance: Decodable {
        let id: String
        let name: String
        let userDataDir: String
        let bindAccountId: String?
    }

    struct DefaultSettings: Decodable {
        let bindAccountId: String?
        let followLocalAccount: Bool?
    }

    static func load(in root: URL) throws -> Self {
        if let db = try ReadOnlySQLite(root.appending(path: "instance_registry.sqlite")),
           let version = try db.rows("PRAGMA user_version", { $0.integer(0) }).first.flatMap({ $0 }),
           version != 0 {
            guard version == 1 else { throw CocoaError(.fileReadUnknown) }
            // The default and custom rows must come from the same database snapshot.
            let rows = try db.rows("""
                WITH active AS (
                  SELECT registry, state FROM instance_registry
                  WHERE registry = 'codex_instances.json' AND active = 1
                )
                SELECT 0 AS ordering, NULL, NULL, NULL,
                  json_extract(state, '$.defaults.bindAccountId'),
                  json_extract(state, '$.defaults.followLocalAccount')
                FROM active
                UNION ALL
                SELECT p.position + 1, p.instance_id, json_extract(p.profile, '$.name'),
                  p.user_data_dir, p.account_id, NULL
                FROM active JOIN instance_profiles AS p USING (registry)
                ORDER BY ordering
                """) { row in
                (row.integer(0), row.text(1), row.text(2), row.text(3), row.text(4), row.integer(5))
            }
            if let defaults = rows.first {
                let instances = try rows.dropFirst().map { row in
                    guard let id = row.1, let name = row.2, let directory = row.3 else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    return Instance(id: id, name: name, userDataDir: directory, bindAccountId: row.4)
                }
                return Self(instances: instances, defaultSettings: DefaultSettings(
                    bindAccountId: defaults.4, followLocalAccount: defaults.5.map { $0 != 0 }
                ))
            }
        }
        return try legacyJSON(in: root, named: "codex_instances.json") ?? Self(instances: [])
    }
}

public struct CodexQuotaSnapshot: Equatable, Sendable {
    public let shortRemaining: Int?
    public let longRemaining: Int?
    public let observedAt: Date
}

struct CockpitAccountIndex: Decodable {
    let currentAccountID: String?
    let accounts: [Account]

    struct Account: Decodable {
        let id: String
        let email: String?
        let planType: String?

        enum CodingKeys: String, CodingKey {
            case id, email
            case planType = "plan_type"
        }
    }

    enum CodingKeys: String, CodingKey {
        case accounts
        case currentAccountID = "current_account_id"
    }

    static func load(in root: URL, bindings: [String]) throws -> Self? {
        if let db = try ReadOnlySQLite(root.appending(path: "codex_accounts.sqlite")) {
            // Keep the active source, default ID and bound summaries in one snapshot.
            let ids = try JSONEncoder().encode(bindings)
            let rows = try db.rows("""
                WITH active AS (
                  SELECT json_extract(state, '$.current_id') AS current_id,
                         json_extract(state, '$.source') AS source
                  FROM account_index_state
                  WHERE singleton = 1 AND json_extract(state, '$.complete') = 1
                ), requested(id) AS (
                  SELECT value FROM json_each(?) UNION SELECT trim(current_id, char(9,10,11,12,13,32)) FROM active
                )
                SELECT current_id, s.account_id, s.email, s.plan_type
                FROM active CROSS JOIN requested AS r
                LEFT JOIN summaries AS s ON s.source = active.source AND s.account_id = r.id
                ORDER BY s.position
                """, parameter: String(decoding: ids, as: UTF8.self)) { row in
                (row.text(0), row.text(1), row.text(2), row.text(3))
            }
            if let first = rows.first {
                return Self(currentAccountID: first.0, accounts: rows.compactMap { row in
                    row.1.map { Account(id: $0, email: row.2, planType: row.3) }
                })
            }
        }
        return try legacyJSON(in: root, named: "codex_accounts.json")
    }
}

struct CockpitQuotaHistory {
    private let db: ReadOnlySQLite?

    init(in root: URL) {
        db = try? ReadOnlySQLite(root.appending(path: "codex-quota-history-v1.sqlite"))
    }

    func latest(for accountID: String) -> CodexQuotaSnapshot? {
        guard let db else { return nil }
        // The index is (account_id, identity, observed_at), not (account_id, observed_at).
        // Seek to both ends. Only trust the tail when the account has a single identity.
        if let rows = try? db.rows("""
            SELECT short_remaining, weekly_remaining, observed_at,
                   identity = (SELECT min(identity) FROM quota_samples WHERE account_id = ?1)
            FROM quota_samples WHERE account_id = ?1
            ORDER BY identity DESC, observed_at DESC LIMIT 1
            """, parameter: accountID, { ($0.integer(3), snapshot($0)) }) {
            guard let (unique, value) = rows.first else { return nil }
            if unique == 1 { return value }
        }
        // Legacy schema or more than one identity: keep the original cross-identity order.
        return try? db.rows("""
            SELECT short_remaining, weekly_remaining, observed_at
            FROM quota_samples WHERE account_id = ?
            ORDER BY observed_at DESC LIMIT 1
            """, parameter: accountID, snapshot).first.flatMap { $0 }
    }

    private func snapshot(_ row: ReadOnlySQLite.Row) -> CodexQuotaSnapshot? {
        guard let millis = row.integer(2), millis > 0 else { return nil }
        let short = percent(row.integer(0))
        let long = percent(row.integer(1))
        guard short != nil || long != nil else { return nil }
        return CodexQuotaSnapshot(
            shortRemaining: long == 0 && short != nil ? 0 : short,
            longRemaining: long,
            observedAt: Date(timeIntervalSince1970: Double(millis) / 1_000)
        )
    }

    private func percent(_ value: Int?) -> Int? {
        value.flatMap { (0...100).contains($0) ? $0 : nil }
    }
}

func canonicalDirectory(_ path: String) -> URL {
    URL(filePath: path, directoryHint: .isDirectory).standardizedFileURL.resolvingSymlinksInPath()
}

private func legacyJSON<T: Decodable>(in root: URL, named name: String) throws -> T? {
    var unreadable = false
    for fileName in [name, name + ".bak"] {
        let url = root.appending(path: fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { continue }
        if let value = try? JSONDecoder().decode(T.self, from: Data(contentsOf: url)) {
            return value
        }
        unreadable = true
    }
    if unreadable { throw CocoaError(.fileReadCorruptFile) }
    return nil
}

private final class ReadOnlySQLite {
    private let db: OpaquePointer

    init?(_ url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        var database: OpaquePointer?
        guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let database else {
            sqlite3_close(database)
            throw CocoaError(.fileReadUnknown)
        }
        db = database
        sqlite3_busy_timeout(db, 100)
    }

    deinit { sqlite3_close(db) }

    func rows<T>(_ sql: String, parameter: String? = nil, _ decode: (Row) -> T) throws -> [T] {
        var prepared: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &prepared, nil) == SQLITE_OK, let prepared else {
            throw CocoaError(.fileReadCorruptFile)
        }
        defer { sqlite3_finalize(prepared) }

        if let parameter {
            let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self) // SQLITE_TRANSIENT
            guard sqlite3_bind_text(prepared, 1, parameter, -1, copy) == SQLITE_OK else {
                throw CocoaError(.fileReadUnknown)
            }
        }

        var result: [T] = []
        var status = sqlite3_step(prepared)
        while status == SQLITE_ROW {
            result.append(decode(Row(statement: prepared)))
            status = sqlite3_step(prepared)
        }
        guard status == SQLITE_DONE else { throw CocoaError(.fileReadUnknown) }
        return result
    }

    struct Row {
        let statement: OpaquePointer

        func text(_ index: Int32) -> String? {
            sqlite3_column_text(statement, index).map { String(cString: $0) }
        }

        func integer(_ index: Int32) -> Int? {
            guard sqlite3_column_type(statement, index) == SQLITE_INTEGER else { return nil }
            return Int(exactly: sqlite3_column_int64(statement, index))
        }
    }
}
