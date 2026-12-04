import AppKit

@MainActor
public struct WorkspaceOnlook: OnlookLifecycle {
    public static let bundleID = "com.onlook.studio"
    let bundleID: String
    let preferredAppURLs: [URL]

    public init(
        bundleID: String = Self.bundleID,
        preferredAppURLs: [URL] = [
            URL(filePath: "/Applications/Onlook.app"),
            FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications/Onlook.app")
        ]
    ) {
        self.bundleID = bundleID
        self.preferredAppURLs = preferredAppURLs
    }

    public func applicationURL() -> URL? {
        let running = runningApplications().compactMap(\.bundleURL)
        let registered = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        return (running + preferredAppURLs + [registered].compactMap { $0 }).first {
            Bundle(url: $0)?.bundleIdentifier == bundleID
        }
    }

    public func runningProcessIDs() -> [Int32] {
        runningApplications().map(\.processIdentifier)
    }

    public func requestQuit(processID: Int32) -> Bool {
        runningApplications().first(where: { $0.processIdentifier == processID })?.terminate() == true
    }

    public func launch(application: URL, codexHome: URL) async throws -> Int32 {
        let options = NSWorkspace.OpenConfiguration()
        options.environment = ["CODEX_HOME": codexHome.path]
        options.activates = true
        options.createsNewApplicationInstance = true
        let launched = try await NSWorkspace.shared.openApplication(at: application, configuration: options)
        guard launched.bundleIdentifier == bundleID, !launched.isTerminated else {
            throw SwitchError.launchFailed
        }
        return launched.processIdentifier
    }

    private func runningApplications() -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter { !$0.isTerminated }
    }
}
