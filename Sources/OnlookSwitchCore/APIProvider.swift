import Foundation
import Darwin

public struct APIEndpoint: Sendable {
    public let url: URL
    private let key: String

    public init(address: String, key: String, localOnly: Bool) throws {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard address.utf8.count <= 2048, !address.contains("\\"),
              var parts = URLComponents(string: address), let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.port.map({ (1...65535).contains($0) }) ?? true,
              !parts.percentEncodedPath.contains("%"), !parts.path.contains("..") else {
            throw SwitchError.catalog("请填写不含密钥、查询参数或用户信息的 API 根地址。")
        }
        let local = ["localhost", "127.0.0.1", "[::1]"].contains(host)
        guard (!localOnly || local), parts.scheme == "https" || (local && parts.scheme == "http") else {
            throw SwitchError.catalog("Cockpit 仅接受本机地址；远程服务必须使用 HTTPS。")
        }
        var path = parts.path
        while path.last == "/" { path.removeLast() }
        parts.path = path.isEmpty ? "/v1" : path
        guard !["/responses", "/models", "/chat/completions"].contains(where: { parts.path.hasSuffix($0) }),
              let url = parts.url else { throw SwitchError.catalog("请填写根地址，例如 https://example.com/v1。") }
        guard Self.validKey(key) else {
            throw SwitchError.catalog("请输入有效的 API Key，不含空格或换行。")
        }
        self.url = url
        self.key = key
    }

    fileprivate static func validKey(_ key: String) -> Bool {
        (1...4096).contains(key.utf8.count) && key.utf8.allSatisfy { (33...126).contains($0) }
    }

    public struct Model: Decodable, Identifiable, Sendable {
        public let id: String
        public let features: [String]
        enum CodingKeys: String, CodingKey { case id, capabilities, supported_endpoints, input_modalities }
        public init(from decoder: Decoder) throws {
            let data = try decoder.container(keyedBy: CodingKeys.self)
            id = (try? data.decode(String.self, forKey: .id)) ?? ""
            let flags = (try? data.decode([String: Bool].self, forKey: .capabilities)) ?? [:]
            var names = flags.filter(\.value).map(\.key).sorted()
            for field in [CodingKeys.capabilities, .supported_endpoints, .input_modalities] {
                names += (try? data.decode([String].self, forKey: field)) ?? []
            }
            features = Array(names.filter { APIEndpoint.validID($0) }.prefix(12))
        }
    }

    fileprivate static func validID(_ id: String) -> Bool {
        (1...160).contains(id.utf8.count) && id.utf8.allSatisfy { byte in
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || "-_.:/+@".utf8.contains(byte)
        }
    }

    public func models() async throws -> [Model] {
        struct Listing: Decodable { let data: [Model] }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 15
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url.appending(path: "models"))
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw SwitchError.catalog("模型列表请求失败（HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)）。检查地址、权限或手动填写模型。")
            }
            var body = Data()
            for try await byte in bytes {
                guard body.count < 2_097_152 else { throw SwitchError.catalog("模型列表超过 2 MiB，请手动输入。") }
                body.append(byte)
            }
            let listing = try JSONDecoder().decode(Listing.self, from: body)
            var ids = Set<String>()
            let models = listing.data.filter { Self.validID($0.id) && ids.insert($0.id).inserted }
            guard !models.isEmpty else { throw SwitchError.catalog("未返回可用模型，请手动填写。") }
            return models
        } catch let error as SwitchError { throw error }
        catch { throw SwitchError.catalog("无法读取模型，请检查服务连接或手动输入模型 ID。") }
    }

    // Each installation is immutable from the switcher's perspective. Never reuse a
    // previous provider's credentials for a changed origin or modify a Cockpit home.
    public func install(model: String, under root: URL) throws -> APIProfile {
        guard Self.validID(model) else { throw SwitchError.catalog("模型 ID 为空或含不支持的字符。") }
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let folder = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let home = folder.resolvingSymlinksInPath()
        let profile = APIProfile(home: home, address: url.absoluteString, model: model)
        do {
            try profile.write("catalog.json", data: profile.catalog())
            try profile.write("config.toml", data: profile.config())
            try profile.write("auth.json", data: JSONEncoder().encode(["OPENAI_API_KEY": key]))
            try profile.write("provider.json", data: JSONEncoder().encode(["address": url.absoluteString, "model": model]))
            return profile
        } catch {
            try? fm.removeItem(at: folder)
            throw SwitchError.catalog("无法创建独立 API 目录。")
        }
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                   newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

public struct APIProfile: Identifiable, Sendable {
    public let home: URL
    public let address: String
    public let model: String
    public var id: String { home.lastPathComponent }
    public var profile: CodexProfile { CodexProfile(id: "api-" + id, name: model, home: home) }
    public static var root: URL {
        URL.applicationSupportDirectory.appending(path: "OnlookSwitch/Providers", directoryHint: .isDirectory)
    }

    fileprivate func config() throws -> Data {
        func quote(_ text: String) throws -> String {
            let encoder = JSONEncoder(); encoder.outputFormatting = .withoutEscapingSlashes
            return String(decoding: try encoder.encode(text), as: UTF8.self)
        }
        return Data("""
        model = \(try quote(model))
        model_provider = "custom"
        model_catalog_json = \(try quote(home.appending(path: "catalog.json").path))
        cli_auth_credentials_store = "file"
        [model_providers.custom]
        name = "Onlook Switch"
        base_url = \(try quote(address))
        wire_api = "responses"
        requires_openai_auth = true
        supports_websockets = false
        request_max_retries = 0
        stream_max_retries = 0
        """.utf8)
    }

    fileprivate func catalog() throws -> Data {
        let entry: [String: Any] = ["slug": model, "display_name": model, "description": "Custom Responses API",
            "supported_reasoning_levels": [], "shell_type": "shell_command", "visibility": "list",
            "supported_in_api": true, "priority": 1, "base_instructions": "You are a coding assistant.",
            "supports_reasoning_summaries": false, "support_verbosity": false,
            "truncation_policy": ["mode": "tokens", "limit": 10000], "supports_parallel_tool_calls": false,
            "experimental_supported_tools": [], "input_modalities": ["text"]]
        return try JSONSerialization.data(withJSONObject: ["models": [entry]], options: .sortedKeys)
    }

    fileprivate func write(_ name: String, data: Data) throws {
        let path = home.appending(path: name).path
        let fd = open(path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw SwitchError.profileChanged }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try file.write(contentsOf: data)
        try file.close()
    }

    private static func secure(_ url: URL, directory: Bool = false) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return false }
        return directory ? info.st_uid == getuid() && info.st_mode & S_IFMT == S_IFDIR && info.st_mode & 0o077 == 0 : privateFile(info)
    }

    private static func privateFile(_ info: stat) -> Bool {
        info.st_uid == getuid() && info.st_mode & 0o077 == 0 && info.st_mode & S_IFMT == S_IFREG &&
            info.st_nlink == 1 && info.st_size <= 65536
    }

    public static func saved(in root: URL = root) -> [APIProfile] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap { dir -> APIProfile? in
            let meta = dir.appending(path: "provider.json")
            guard UUID(uuidString: dir.lastPathComponent) != nil, secure(dir, directory: true), secure(meta),
                  let bytes = try? Data(contentsOf: meta), let item = try? JSONDecoder().decode([String: String].self, from: bytes),
                  let address = item["address"], let model = item["model"], APIEndpoint.validID(model),
                  (try? APIEndpoint(address: address, key: "check", localOnly: false).url.absoluteString) == address else { return nil }
            return APIProfile(home: dir.resolvingSymlinksInPath(), address: address, model: model)
        }.sorted { $0.model < $1.model }
    }

    public func validated() throws -> [CodexProfile] {
        func read(_ name: String) throws -> Data {
            let url = home.appending(path: name)
            let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            guard fd >= 0 else { throw SwitchError.profileChanged }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var st = stat()
            guard fstat(fd, &st) == 0, Self.privateFile(st), let data = try file.read(upToCount: 65537),
                  data.count == st.st_size else { throw SwitchError.profileChanged }
            return data
        }
        guard Self.secure(home, directory: true), try read("config.toml") == config(),
              try read("catalog.json") == catalog(),
              let auth = try? JSONDecoder().decode([String: String].self, from: read("auth.json")),
              auth.count == 1, let key = auth["OPENAI_API_KEY"], APIEndpoint.validKey(key) else {
            throw SwitchError.catalog("API 配置、认证模式或文件权限已变更。请新建连接。")
        }
        return [profile]
    }
}
