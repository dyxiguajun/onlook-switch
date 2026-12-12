import Darwin
import Foundation
import Security
import os

/// Login and limits reported by the selected Codex home, not proof of a running Onlook session.
public struct CodexStatus: Sendable {
    public let login: String
    public let quota: CodexQuotaSnapshot?
    public let quotaNote: String?

    private static let busy = OSAllocatedUnfairLock(initialState: false)

    public static func read(home: URL) async throws -> Self {
        try Task.checkCancellation()
        guard busy.withLock({ busy in
            if busy { return false }
            busy = true
            return true
        }) else { throw Failure.busy }
        defer { busy.withLock { $0 = false } }
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let result: Self = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // Never block the main actor or a cooperative executor in poll/signature verification.
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result { try run(home: home, cancelled: cancelled) })
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
        try Task.checkCancellation()
        return result
    }

    private static func executable() throws -> URL {
        let path = URL(filePath: "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex")
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let rule = #"anchor apple generic and identifier "codex" and certificate leaf[subject.OU] = "2DC432GLL2""#
        guard path.resolvingSymlinksInPath().path == path.path,
              SecStaticCodeCreateWithPath(path as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), requirement) == errSecSuccess
        else { throw Failure.unavailable }
        return path
    }

    private static func run(home: URL, cancelled: OSAllocatedUnfairLock<Bool>) throws -> Self {
        guard home.isFileURL, home.path.hasPrefix("/"), home.host().map({ $0.isEmpty || $0 == "localhost" }) ?? true,
              let directory = canonical(home.path), directory != "/",
              (try? home.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { throw Failure.home }
        let child = Process()
        child.executableURL = try executable()
        child.arguments = ["--no-daemon", "app-server", "--listen", "stdio://"]
        child.currentDirectoryURL = URL(filePath: "/", directoryHint: .isDirectory)
        // No inherited provider, token or loader overrides. Keep the CLI's own auth store,
        // configured provider and proxy settings; never silently force a direct route.
        let allowed = ["HOME", "TMPDIR", "LANG", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY",
                       "SSL_CERT_FILE", "SSL_CERT_DIR", "CODEX_CA_CERTIFICATE"]
        var env = ProcessInfo.processInfo.environment.filter { allowed.contains($0.key.uppercased()) }
        env["CODEX_HOME"] = directory
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        child.environment = env
        let input = Pipe(), output = Pipe(), exited = DispatchSemaphore(value: 0)
        child.standardInput = input
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        child.terminationHandler = { _ in exited.signal() }
        if cancelled.withLock({ $0 }) { throw CancellationError() }
        guard canonical(home.path) == directory else { throw Failure.home }
        do { try child.run() } catch { throw Failure.unavailable }
        defer {
            try? input.fileHandleForWriting.close() // EOF normally shuts down this private server.
            try? output.fileHandleForReading.close()
            if exited.wait(timeout: .now() + .milliseconds(300)) == .timedOut, child.isRunning {
                child.terminate()
                if exited.wait(timeout: .now() + .milliseconds(300)) == .timedOut, child.isRunning {
                    _ = kill(child.processIdentifier, SIGKILL)
                    _ = exited.wait(timeout: .now() + .milliseconds(300))
                }
            }
        }
        let result = try exchange(home: URL(filePath: directory, directoryHint: .isDirectory),
                                  writer: input.fileHandleForWriting, reader: output.fileHandleForReading,
                                  cancelled: { cancelled.withLock { $0 } })
        guard canonical(home.path) == directory else { throw Failure.home }
        return result
    }

    private static func canonical(_ path: String) -> String? {
        guard path.hasPrefix("/"), !path.utf8.contains(0), let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(validatingCString: resolved)
    }

    // The checks supply pipes, never an alternative executable or signing policy.
    package static func exchange(home: URL, writer: FileHandle, reader: FileHandle,
                                 timeout: Duration = .seconds(12), cancelled: () -> Bool = { false }) throws -> Self {
        var rpc = try Channel(writer: writer, reader: reader, timeout: timeout)
        try rpc.send(#"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"onlook_switch","version":"1"}}}"#, cancelled)
        let hello: Hello = try rpc.receive(1, cancelled)
        guard let selected = canonical(home.path), canonical(hello.codexHome) == selected else { throw Failure.home }
        try rpc.send(#"{"method":"initialized","params":{}}"#, cancelled)
        try rpc.send(#"{"id":2,"method":"account/read","params":{"refreshToken":false}}"#, cancelled)
        let auth: Login = try rpc.receive(2, cancelled)
        guard let account = auth.account else {
            return Self(login: auth.requiresOpenaiAuth ? "未登录" : "登录状态未知", quota: nil, quotaNote: "没有可查询的 ChatGPT 账号")
        }
        guard account.type == "chatgpt" else {
            return Self(login: account.type == "apiKey" ? "API Key" : "非 ChatGPT 登录", quota: nil, quotaNote: "此登录方式不提供 ChatGPT 额度")
        }
        let login = account.label
        do {
            try rpc.send(#"{"id":3,"method":"account/rateLimits/read","params":{"excludeResetCreditDetails":true}}"#, cancelled)
            let limits: Limits = try rpc.receive(3, cancelled)
            if let requested = auth.workspaceRouting?.chatgptAccountId, let returned = limits.accountId,
               requested != returned { throw Failure.home }
            let bucket = try limits.codexBucket()
            let windows = [bucket.primary, bucket.secondary].compactMap { $0 }
            func remaining(_ minutes: Int) -> Int? {
                let matches = windows.filter { $0.windowDurationMins == minutes }
                guard matches.count == 1, let used = matches.first?.usedPercent, (0...100).contains(used) else { return nil }
                return 100 - used
            }
            let short = remaining(300), long = remaining(10080)
            guard short != nil || long != nil else { throw Failure.invalid }
            let quota = CodexQuotaSnapshot(shortRemaining: short, longRemaining: long, observedAt: Date())
            let blocked = limits.ordinaryUsageAllowed == false || bucket.spendControlReached == true || bucket.rateLimitReachedType != nil
            return Self(login: login, quota: quota, quotaNote: blocked ? "客户端报告用量受限" : nil)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let note = error as? Failure == .timeout ? "额度查询超时" : "无法确认该登录的 Codex 额度"
            return Self(login: login, quota: nil, quotaNote: note)
        }
    }
}

private enum Failure: LocalizedError {
    case busy, unavailable, home, timeout, invalid
    var errorDescription: String? {
        switch self {
        case .busy: "已有 Codex 查询正在运行。"
        case .unavailable: "无法启动已验证的官方 Codex，请检查 ChatGPT.app 安装。"
        case .home: "无法确认所选 Codex 目录，请刷新实例。"
        case .timeout: "Codex 登录查询超时。"
        case .invalid: "未能获取有效的 Codex 客户端响应。"
        }
    }
}

private struct Hello: Decodable { let codexHome: String }
private struct Login: Decodable {
    let requiresOpenaiAuth: Bool
    let account: Account?
    let workspaceRouting: Routing?
    struct Routing: Decodable { let chatgptAccountId: String? }
    struct Account: Decodable {
        let type: String
        let email: String?
        var label: String {
            guard let email, email.utf8.count <= 254,
                  email.range(of: #"\A[\w.+%-]+@[\w.-]+\.[\w-]+\z"#, options: .regularExpression) != nil
            else { return "ChatGPT（未提供邮箱）" }
            return email
        }
    }
}

private struct Limits: Decodable {
    let accountId: String?
    let ordinaryUsageAllowed: Bool?
    let rateLimits: Bucket?
    let rateLimitsByLimitId: [String: Bucket]?
    struct Bucket: Decodable {
        let limitId: String?
        let primary, secondary: Window?
        let spendControlReached: Bool?
        let rateLimitReachedType: String?
    }
    struct Window: Decodable { let usedPercent, windowDurationMins: Int? }
    func codexBucket() throws -> Bucket {
        let selected = rateLimitsByLimitId.map { $0["codex"] } ?? rateLimits
        guard let selected, selected.limitId == nil || selected.limitId == "codex" else { throw Failure.invalid }
        return selected
    }
}

/// Newline-delimited JSON with a single wall-clock and byte budget, including notifications.
private struct Channel {
    private let input, output: Int32
    private let deadline: ContinuousClock.Instant
    private var pending = Data()
    private var budget = 512 * 1024
    private struct Header: Decodable { let id: Int?; let method: String?; let error: RPCError? }
    private struct RPCError: Decodable {}
    private struct Reply<T: Decodable>: Decodable { let result: T }

    init(writer: FileHandle, reader: FileHandle, timeout: Duration) throws {
        input = writer.fileDescriptor
        output = reader.fileDescriptor
        deadline = .now + timeout
        guard fcntl(input, F_SETNOSIGPIPE, 1) == 0, fcntl(input, F_SETFL, O_NONBLOCK) == 0,
              fcntl(output, F_SETFL, O_NONBLOCK) == 0 else { throw Failure.invalid }
    }

    private func check(_ cancelled: () -> Bool) throws {
        if cancelled() { throw CancellationError() }
        if ContinuousClock.now >= deadline { throw Failure.timeout }
    }

    func send(_ line: String, _ cancelled: () -> Bool) throws {
        try check(cancelled)
        let bytes = Array((line + "\n").utf8) // Fixed requests are each smaller than PIPE_BUF.
        guard Darwin.write(input, bytes, bytes.count) == bytes.count else { throw Failure.invalid }
    }

    mutating func receive<T: Decodable>(_ id: Int, _ cancelled: () -> Bool) throws -> T {
        let decoder = JSONDecoder()
        var chunk = [UInt8](repeating: 0, count: 8192)
        while true {
            try check(cancelled)
            if let end = pending.firstIndex(of: 10) {
                let line = pending[..<end]
                pending.removeSubrange(...end)
                guard let header = try? decoder.decode(Header.self, from: line) else { throw Failure.invalid }
                if header.method != nil || header.id != id { continue }
                guard header.error == nil, let reply = try? decoder.decode(Reply<T>.self, from: line) else { throw Failure.invalid }
                return reply.result
            }
            var fd = pollfd(fd: output, events: Int16(POLLIN), revents: 0)
            let ready = poll(&fd, 1, 40)
            if ready == 0 || (ready < 0 && errno == EINTR) { continue }
            guard ready > 0, budget > 0 else { throw Failure.invalid }
            let n = Darwin.read(output, &chunk, min(chunk.count, budget))
            if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
            guard n > 0 else { throw Failure.invalid }
            budget -= n
            pending.append(contentsOf: chunk.prefix(n))
        }
    }
}
