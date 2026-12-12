import AppKit
import Darwin
import Security

/// Observed backend processes, not the active project, an account or a running task.
public struct OnlookAgents: Sendable {
    public let summary: String
    public let profileID: String?

    private init(_ summary: String, profileID: String? = nil) {
        self.summary = summary
        self.profileID = profileID
    }

    public static func observe(profiles: [CodexProfile]) async -> Self {
        let parents = await MainActor.run { WorkspaceOnlook().runningProcessIDs() }
        guard let pid = parents.first else { return Self("Onlook 未运行") }
        guard parents.count == 1 else { return Self("多个 Onlook 进程，无法确定实例") }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let apps = [URL(filePath: "/Applications/Onlook.app"), home.appending(path: "Applications/Onlook.app")]
        guard let path = executable(pid),
              let app = apps.first(where: { path == $0.path + "/Contents/MacOS/Onlook" }),
              trustedOnlook(pid) else { return unknown }
        let result = inspect(parent: pid, app: app, home: home, profiles: profiles)
        return await MainActor.run { WorkspaceOnlook().runningProcessIDs() == parents } ? result : unknown
    }

    private static let unknown = Self("Onlook 后端未确认")

    private static func trustedOnlook(_ pid: pid_t) -> Bool {
        var code: SecCode?
        var requirement: SecRequirement?
        let rule = #"anchor apple generic and identifier "com.onlook.studio" and certificate leaf[subject.OU] = "WLQ3KTS8SZ""#
        let attributes = [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess, let requirement else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    // The test harness supplies an isolated process tree and synthetic installation roots.
    package static func inspect(parent: pid_t, app: URL, home: URL, profiles: [CodexProfile]) -> Self {
        guard parent > 0 else { return unknown }
        let cache = home.appending(path: "Library/Caches/onlook-studio").path + "/"
        let sdk = app.appending(path: "Contents/Resources/app.asar.unpacked/node_modules/@anthropic-ai").path + "/"
        var children = [pid_t](repeating: 0, count: 128)
        let capacity = Int32(children.count * MemoryLayout<pid_t>.stride)
        let bytes = proc_listpids(UInt32(PROC_PPID_ONLY), UInt32(parent), &children, capacity)
        guard bytes >= 0, bytes < capacity else { return unknown }
        var codex: [(pid_t, String)] = []
        var claude = 0
        for pid in children.prefix(Int(bytes) / MemoryLayout<pid_t>.stride) {
            guard let path = executable(pid) else { return unknown }
            if path.hasPrefix(cache), path.dropFirst(cache.count).wholeMatch(of:
                #/codex-[0-9]+\.[0-9]+\.[0-9]+/vendor/(aarch64|x86_64)-apple-darwin/bin/codex/#) != nil {
                codex.append((pid, path))
            } else if path.hasPrefix(sdk), path.dropFirst(sdk.count).wholeMatch(of:
                #/claude-agent-sdk-darwin-(arm64|x64)/claude/#) != nil {
                claude += 1
            }
        }
        if codex.count + claude > 1 {
            let names = [codex.isEmpty ? nil : "Codex", claude == 0 ? nil : "Claude"].compactMap { $0 }
            return Self("检测到多个后端（\(names.joined(separator: "、"))），实例未确认")
        }
        guard let (pid, path) = codex.first else {
            return Self(claude == 1 ? "检测到 Claude 后端" : "Onlook 运行中，未发现已知后端")
        }
        guard let files = openFiles(pid, parent: parent), let profile = match(files, profiles: profiles),
              executable(pid) == path else {
            return Self("检测到 Codex 后端，实例未确认")
        }
        return Self("检测到 Codex 后端 · 目录「\(profile.name)」", profileID: profile.id)
    }

    private static func executable(_ pid: pid_t) -> String? {
        var buffer = [UInt8](repeating: 0, count: Int(4 * MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(bytes: buffer.prefix(Int(length)), encoding: .utf8)
    }

    private struct FileID: Hashable {
        let device: UInt32
        let inode: UInt64
    }

    // Only compare vnode identifiers. Never obtain fd paths, command lines, environment or contents.
    private static func openFiles(_ pid: pid_t, parent: pid_t) -> Set<FileID>? {
        func start() -> UInt64? {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
                  info.pbi_ppid == UInt32(parent), info.pbi_uid == getuid() else { return nil }
            return info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
        }
        guard let before = start() else { return nil }
        var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: 1024)
        let stride = MemoryLayout<proc_fdinfo>.stride
        let capacity = Int32(descriptors.count * stride)
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &descriptors, capacity)
        guard bytes > 0, bytes < capacity else { return nil }
        var files = Set<FileID>()
        for fd in descriptors.prefix(Int(bytes) / stride) where fd.proc_fdtype == PROX_FDTYPE_VNODE {
            var metadata = vnode_fdinfo()
            let size = Int32(MemoryLayout<vnode_fdinfo>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEINFO, &metadata, size) == size else { return nil }
            let node = metadata.pvi.vi_stat
            files.insert(FileID(device: node.vst_dev, inode: node.vst_ino))
        }
        return start() == before ? files : nil
    }

    private static func match(_ files: Set<FileID>, profiles: [CodexProfile]) -> CodexProfile? {
        var match: CodexProfile?
        for profile in profiles {
            for name in ["state_5.sqlite", "sqlite/state_5.sqlite"] {
                let db = profile.home.appending(path: name, directoryHint: .notDirectory)
                var info = stat()
                guard stat(db.path, &info) == 0,
                      files.contains(FileID(device: UInt32(bitPattern: info.st_dev), inode: info.st_ino)) else { continue }
                guard match == nil, profile.unavailableReason == nil, !profile.id.isEmpty,
                      info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
                      db.resolvingSymlinksInPath().path == db.path,
                      profiles.filter({ $0.id == profile.id }).count == 1 else { return nil }
                match = profile
            }
        }
        return match
    }
}
