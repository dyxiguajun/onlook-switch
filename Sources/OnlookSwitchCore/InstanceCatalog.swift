import Foundation

public struct CodexProfile: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let home: URL
    public let unavailableReason: String?

    public init(id: String, name: String, home: URL, unavailableReason: String? = nil) {
        self.id = id
        self.name = name
        self.home = home
        self.unavailableReason = unavailableReason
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
        let registry = try registryURL()
        let records: [Record]
        do {
            records = try JSONDecoder().decode(Registry.self, from: Data(contentsOf: registry)).instances
        } catch {
            throw SwitchError.catalog("无法读取 Cockpit 的 Codex 实例清单。请在 Cockpit 中确认实例仍然存在。")
        }

        let defaultHome = home.appending(path: ".codex", directoryHint: .isDirectory).resolvingSymlinksInPath()
        let homeCounts = Dictionary(grouping: records, by: \.home).mapValues(\.count)
        let idCounts = Dictionary(grouping: records, by: \.id).mapValues(\.count)
        let profiles = records.filter { idCounts[$0.id] == 1 }.map { record in
            CodexProfile(id: record.id, name: record.name, home: record.home, unavailableReason:
                unavailableReason(record, defaultHome: defaultHome, homeCount: homeCounts[record.home] ?? 0))
        }
        return profiles.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func unavailableReason(_ record: Record, defaultHome: URL, homeCount: Int) -> String? {
        guard record.userDataDir.hasPrefix("/"), record.home != defaultHome, homeCount == 1 else {
            return "此实例需要独立的 Codex 目录"
        }
        guard let binding = record.bindAccountId?.trimmingCharacters(in: .whitespacesAndNewlines), !binding.isEmpty else {
            return "请先在 Cockpit 中绑定账号"
        }
        guard binding != "__api_service__", binding != "codex_local_access_runtime",
              !binding.hasPrefix("__provider_gateway__:") else {
            return "请选择直接绑定账号的实例"
        }
        // Only inspect file metadata. Codex opens its own authentication store.
        let authFile = record.home.appending(path: "auth.json", directoryHint: .notDirectory)
        let resolvedAuth = authFile.resolvingSymlinksInPath()
        guard resolvedAuth.deletingLastPathComponent() == record.home,
              (try? resolvedAuth.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            return "请先在 Cockpit 中启动该实例一次"
        }
        return nil
    }

    private func registryURL() throws -> URL {
        let registryName = "codex_instances.json"
        let dev = environment["COCKPIT_TOOLS_PROFILE"]?.lowercased() == "dev"
        let profile = dev ? ".cockpit_tools_dev" : ".cockpit_tools"
        let legacy = dev ? ".antigravity_cockpit_dev" : ".antigravity_cockpit"

        if let override = environment["COCKPIT_TOOLS_DATA_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            return try requireRegistry(in: URL(filePath: override, directoryHint: .isDirectory), named: registryName)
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
                return try requireRegistry(in: URL(filePath: configured, directoryHint: .isDirectory), named: registryName)
            }
        }

        let folders = [profile, legacy].map { home.appending(path: $0, directoryHint: .isDirectory) }
        for folder in folders {
            if let registry = try? requireRegistry(in: folder, named: registryName) {
                return registry
            }
        }
        throw SwitchError.catalog("在 Cockpit 的 Codex 多开管理中创建实例并绑定账号，然后点刷新。")
    }

    private func requireRegistry(in folder: URL, named name: String) throws -> URL {
        let file = folder.appending(path: name, directoryHint: .notDirectory)
        guard files.isReadableFile(atPath: file.path) else {
            throw SwitchError.catalog("Cockpit 的数据目录中没有可读的 Codex 实例清单。")
        }
        return file
    }

    private struct Registry: Decodable {
        let instances: [Record]
    }

    private struct Record: Decodable {
        let id: String
        let name: String
        let userDataDir: String
        let bindAccountId: String?

        var home: URL {
            URL(filePath: userDataDir, directoryHint: .isDirectory).standardizedFileURL.resolvingSymlinksInPath()
        }
    }
}
