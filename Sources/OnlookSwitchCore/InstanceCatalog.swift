import Darwin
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

    func validate(against current: CodexProfile?) throws {
        guard let current, current.id == id, current.home == home, current.accountID == accountID else {
            throw SwitchError.profileChanged
        }
        if let reason = current.unavailableReason { throw SwitchError.profileUnavailable(reason) }
    }
}

// stat follows aliases without repeatedly resolving every path component in Foundation.
// Device + inode also catches aliases on case-insensitive volumes.
private enum DirectoryKey: Hashable {
    case file(dev_t, ino_t)
    case missing(URL)

    init(_ path: String) {
        var info = stat()
        let resolved = path.contains("/..") || !path.hasPrefix("/") ? canonicalDirectory(path).path : path
        self = stat(resolved, &info) == 0 ? .file(info.st_dev, info.st_ino) : .missing(canonicalDirectory(path))
    }
}

public struct InstanceCatalog: Sendable {
    private let home: URL
    private let environment: [String: String]
    private var files: FileManager { .default }

    public init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.home = home
        self.environment = environment
    }

    public func load() throws -> [CodexProfile] {
        try read(only: nil)
    }

    // Never reuse the display snapshot to authorize a launch. Re-read the registry,
    // including every potential ID/path collision, but not unrelated display data.
    public func checked(_ selected: CodexProfile) async throws {
        try selected.validate(against: read(only: selected.id).first)
    }

    public func refresh() async throws -> [CodexProfile] { try load() }

    private func read(only selected: String?) throws -> [CodexProfile] {
        let root = try dataDirectory()
        let registry: CockpitInstanceRegistry
        do {
            registry = try CockpitInstanceRegistry.load(in: root)
        } catch {
            throw SwitchError.catalog("无法读取 Cockpit 的 Codex 实例清单。请在 Cockpit 中确认实例仍然存在。")
        }

        let display = selected == nil
        let needsIndex = display || (selected == CodexProfile.defaultID && registry.defaultSettings?.followLocalAccount != false)
        var index: CockpitAccountIndex?
        if needsIndex {
            var bindings = display ? registry.instances.compactMap(\.bindAccountId) : []
            if let id = registry.defaultSettings?.bindAccountId { bindings.append(id) }
            index = try? CockpitAccountIndex.load(in: root, bindings: bindings.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
        }
        let summaries = Dictionary((index?.accounts ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let quotaHistory = display ? CockpitQuotaHistory(in: root) : nil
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
                quota: accountID.flatMap { quotaHistory?.latest(for: $0) }
            )
        }

        var result: [CodexProfile] = []
        if display || selected == CodexProfile.defaultID {
            result.append(profile(id: CodexProfile.defaultID, name: "默认实例", directory: target, binding: binding, reason: nil))
            if !display { return result }
        }
        let custom = registry.instances.filter { $0.id != CodexProfile.defaultID }
        let defaultKey = DirectoryKey(target.path)
        let homes = Dictionary(grouping: custom, by: { DirectoryKey($0.userDataDir) }).mapValues(\.count)
        let ids = Dictionary(grouping: custom, by: \.id).mapValues(\.count)
        let profiles = custom.filter { (display || $0.id == selected) && ids[$0.id] == 1 }.map { instance in
            let directory = canonicalDirectory(instance.userDataDir)
            let key = DirectoryKey(directory.path)
            let needsDirectory = !instance.userDataDir.hasPrefix("/") || key == defaultKey || homes[key] != 1
            var reason: String?
            if needsDirectory {
                reason = "此实例需要独立的 Codex 目录"
            } else if instance.bindAccountId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                reason = "请先在 Cockpit 中绑定账号"
            }
            return profile(id: instance.id, name: instance.name, directory: directory, binding: instance.bindAccountId, reason: reason)
        }
        return result + profiles.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func unavailableReason(for directory: URL, binding: String?) -> String? {
        if let binding, binding == "__api_service__" || binding == "codex_local_access_runtime"
            || binding.hasPrefix("__provider_gateway__:") {
            return "请选择直接绑定账号的实例"
        }

        // Only inspect credential file metadata. Codex opens its own authentication store.
        let auth = directory.appending(path: "auth.json", directoryHint: .notDirectory)
        var info = stat()
        guard lstat(auth.path, &info) == 0,
              info.st_mode & S_IFMT == S_IFREG || (info.st_mode & S_IFMT == S_IFLNK &&
                auth.resolvingSymlinksInPath().deletingLastPathComponent() == directory &&
                stat(auth.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG) else {
            return "请先在 Cockpit 中启动该实例一次"
        }
        // Cockpit writes this sign-in marker separately from credentials.
        if let binding {
            do {
                if let projected = try projectedAccount(in: directory), projected != binding {
                    return "账号绑定已变更，请先在 Cockpit 中启动该实例"
                }
            } catch {
                return "无法确认此实例的账号绑定，请在 Cockpit 中重新启动该实例"
            }
        }
        return nil
    }

    private func projectedAccount(in directory: URL) throws -> String? {
        struct Projection: Decodable {
            let writer: String
            let account_id: String
        }
        let expected = directory.appending(path: ".cockpit_codex_auth.json", directoryHint: .notDirectory)
        let fd = open(expected.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              let data = try file.read(upToCount: 65537), data.count <= 65536 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let projection = try JSONDecoder().decode(Projection.self, from: data)
        return projection.writer == "cockpit" ? projection.account_id : nil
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
