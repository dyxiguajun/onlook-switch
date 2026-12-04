import Foundation

public struct CodexProfile: Identifiable, Equatable, Sendable {
    public static let defaultID = "__default__"

    public let id: String
    public let name: String
    public let home: URL
    public let unavailableReason: String?
    public let accountEmail: String?
    public let planType: String?
    public let quota: CodexQuotaSnapshot?
    let accountID: String?

    public init(
        id: String, name: String, home: URL, unavailableReason: String? = nil,
        accountID: String? = nil, accountEmail: String? = nil,
        planType: String? = nil, quota: CodexQuotaSnapshot? = nil
    ) {
        self.id = id
        self.name = name
        self.home = home
        self.unavailableReason = unavailableReason
        self.accountID = accountID
        self.accountEmail = accountEmail
        self.planType = planType
        self.quota = quota
    }
}

public struct InstanceCatalog {
    private let home: URL
    private let environment: [String: String]
    private let files: FileManager

    public init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        files: FileManager = .default
    ) {
        self.home = home
        self.environment = environment
        self.files = files
    }

    public func load() throws -> [CodexProfile] {
        let root = try dataDirectory()
        let registry: CockpitInstanceRegistry
        do {
            registry = try CockpitInstanceRegistry.load(in: root)
        } catch {
            throw SwitchError.catalog("无法读取 Cockpit 的 Codex 实例清单。请在 Cockpit 中确认实例仍然存在。")
        }

        let index = try? CockpitAccountIndex.load(in: root)
        let summaries = Dictionary((index?.accounts ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let quotaHistory = CockpitQuotaHistory(in: root)
        let target = canonicalDirectory(home.appending(path: ".codex").path)
        let binding = registry.defaultSettings?.followLocalAccount == false
            ? registry.defaultSettings?.bindAccountId : index?.currentAccountID

        func profile(id: String, name: String, directory: URL, binding: String?, reason: String?) -> CodexProfile {
            let accountID = binding?.trimmingCharacters(in: .whitespacesAndNewlines)
            let summary = accountID.flatMap { summaries[$0] }
            return CodexProfile(
                id: id, name: name, home: directory,
                unavailableReason: reason ?? unavailableReason(for: directory, binding: accountID),
                accountID: accountID,
                accountEmail: summary?.email, planType: summary?.planType,
                quota: accountID.flatMap { quotaHistory.latest(for: $0) }
            )
        }

        let defaultProfile = profile(
            id: CodexProfile.defaultID, name: "默认实例", directory: target, binding: binding, reason: nil
        )
        let custom = registry.instances.filter { $0.id != CodexProfile.defaultID }
        let homes = Dictionary(grouping: custom, by: \.home).mapValues(\.count)
        let ids = Dictionary(grouping: custom, by: \.id).mapValues(\.count)
        let profiles = custom.filter { ids[$0.id] == 1 }.map { instance in
            let needsDirectory = !instance.userDataDir.hasPrefix("/") || instance.home == target || homes[instance.home] != 1
            var reason: String?
            if needsDirectory {
                reason = "此实例需要独立的 Codex 目录"
            } else if instance.bindAccountId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                reason = "请先在 Cockpit 中绑定账号"
            }
            return profile(id: instance.id, name: instance.name, directory: instance.home, binding: instance.bindAccountId, reason: reason)
        }
        return [defaultProfile] + profiles.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func unavailableReason(for directory: URL, binding: String?) -> String? {
        if let binding, binding == "__api_service__" || binding == "codex_local_access_runtime"
            || binding.hasPrefix("__provider_gateway__:") {
            return "请选择直接绑定账号的实例"
        }

        // Only inspect credential file metadata. Codex opens its own authentication store.
        let auth = directory.appending(path: "auth.json", directoryHint: .notDirectory).resolvingSymlinksInPath()
        guard auth.deletingLastPathComponent() == directory,
              (try? auth.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            return "请先在 Cockpit 中启动该实例一次"
        }
        // Cockpit writes this sign-in marker separately from credentials.
        if let binding, let projected = projectedAccount(in: directory), projected != binding {
            return "账号绑定已变更，请先在 Cockpit 中启动该实例"
        }
        return nil
    }

    private func projectedAccount(in directory: URL) -> String? {
        struct Projection: Decodable {
            let writer: String
            let account_id: String
        }
        let expected = directory.appending(path: ".cockpit_codex_auth.json")
        let resolved = expected.resolvingSymlinksInPath()
        guard resolved.path == expected.path,
              let data = try? Data(contentsOf: resolved),
              let projection = try? JSONDecoder().decode(Projection.self, from: data),
              projection.writer == "cockpit" else { return nil }
        return projection.account_id
    }

    private func dataDirectory() throws -> URL {
        let dev = environment["COCKPIT_TOOLS_PROFILE"]?.lowercased() == "dev"
        let profile = dev ? ".cockpit_tools_dev" : ".cockpit_tools"
        let legacy = dev ? ".antigravity_cockpit_dev" : ".antigravity_cockpit"

        if let override = environment["COCKPIT_TOOLS_DATA_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            return try requireRegistry(in: URL(filePath: override, directoryHint: .isDirectory))
        }

        let preference = home.appending(path: profile + "-data-root.json", directoryHint: .notDirectory)
        if files.fileExists(atPath: preference.path) {
            let configured: String?
            do {
                configured = try JSONDecoder().decode(String?.self, from: Data(contentsOf: preference))
            } catch {
                throw SwitchError.catalog("无法读取 Cockpit 的数据目录设置。")
            }
            if let configured {
                guard configured.hasPrefix("/") else {
                    throw SwitchError.catalog("Cockpit 的数据目录需要是绝对路径。")
                }
                return try requireRegistry(in: URL(filePath: configured, directoryHint: .isDirectory))
            }
        }

        for name in [profile, legacy] {
            let folder = home.appending(path: name, directoryHint: .isDirectory)
            if let root = try? requireRegistry(in: folder) { return root }
        }
        throw SwitchError.catalog("在 Cockpit 的 Codex 多开管理中创建实例并绑定账号，然后点刷新。")
    }

    private func requireRegistry(in folder: URL) throws -> URL {
        let names = ["instance_registry.sqlite", "codex_instances.json", "codex_instances.json.bak",
                     "codex_accounts.sqlite", "codex_accounts.json"]
        guard names.contains(where: { files.isReadableFile(atPath: folder.appending(path: $0).path) }) else {
            throw SwitchError.catalog("Cockpit 的数据目录中没有可读的 Codex 实例清单。")
        }
        return folder
    }
}
