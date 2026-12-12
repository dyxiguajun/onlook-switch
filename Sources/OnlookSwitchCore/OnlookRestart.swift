import Foundation

public enum SwitchError: LocalizedError, Equatable {
    case catalog(String)
    case profileChanged
    case profileUnavailable(String)
    case onlookMissing
    case moreThanOneOnlook
    case quitRefused
    case quitTimedOut
    case anotherLaunch
    case launchFailed

    public var errorDescription: String? {
        switch self {
        case .catalog(let message), .profileUnavailable(let message):
            message
        case .profileChanged:
            "Cockpit 实例有变化。请刷新列表后重新选择。"
        case .onlookMissing:
            "没有找到 Onlook.app。请确认 Onlook 安装在「应用程序」目录。"
        case .moreThanOneOnlook:
            "目前有多个 Onlook 正在运行。请保留要切换的那个窗口，再重试。"
        case .quitRefused:
            "Onlook 未接受退出请求。请检查 Onlook 中是否有提示。"
        case .quitTimedOut:
            "Onlook 仍在退出。请检查是否有提示或正在进行的任务，再重试。"
        case .anotherLaunch:
            "Onlook 已从别处打开。请再点一次切换以应用所选实例。"
        case .launchFailed:
            "Onlook 未能重新打开。请保持所选实例，点击重试。"
        }
    }
}

@MainActor
public protocol OnlookLifecycle {
    func applicationURL() -> URL?
    func runningProcessIDs() -> [Int32]
    func requestQuit(processID: Int32) -> Bool
    func launch(application: URL, codexHome: URL) async throws -> Int32
}

public enum SwitchPhase: Equatable {
    case quitting
    case opening
}

@MainActor
public struct OnlookRestart {
    private let lifecycle: any OnlookLifecycle
    private let validate: (CodexProfile) async throws -> Void
    private let timeout: Duration
    private let interval: Duration

    private init(
        lifecycle: any OnlookLifecycle,
        validate: @escaping (CodexProfile) async throws -> Void,
        timeout: Duration = .seconds(15),
        interval: Duration = .milliseconds(200)
    ) {
        self.lifecycle = lifecycle
        self.validate = validate
        self.timeout = timeout
        self.interval = interval
    }

    public func apply(_ profile: CodexProfile, progress: (SwitchPhase) -> Void = { _ in }) async throws -> Int32 {
        try await validate(profile)
        guard let app = lifecycle.applicationURL() else { throw SwitchError.onlookMissing }

        let running = lifecycle.runningProcessIDs()
        guard running.count <= 1 else { throw SwitchError.moreThanOneOnlook }
        if let previous = running.first {
            progress(.quitting)
            // The app may have closed between the lookup and the quit request.
            if !lifecycle.requestQuit(processID: previous), lifecycle.runningProcessIDs().contains(previous) {
                throw SwitchError.quitRefused
            }
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: timeout)
            while lifecycle.runningProcessIDs().contains(previous) {
                guard clock.now < deadline else { throw SwitchError.quitTimedOut }
                try await Task.sleep(for: interval)
            }
        }

        // Recheck after quit in case the selected Cockpit profile changed during the wait.
        try await validate(profile)
        guard lifecycle.runningProcessIDs().isEmpty else { throw SwitchError.anotherLaunch }
        progress(.opening)
        do {
            return try await lifecycle.launch(application: app, codexHome: profile.home)
        } catch {
            throw SwitchError.launchFailed
        }
    }

    public init(lifecycle: any OnlookLifecycle, catalog: InstanceCatalog) {
        self.init(lifecycle: lifecycle) { profile in
            try await catalog.checked(profile)
        }
    }

    public init(
        lifecycle: any OnlookLifecycle, profiles: @escaping () throws -> [CodexProfile],
        timeout: Duration = .seconds(15), interval: Duration = .milliseconds(200)
    ) {
        self.init(lifecycle: lifecycle, validate: { profile in
            try profile.validate(against: profiles().first { $0.id == profile.id })
        }, timeout: timeout, interval: interval)
    }
}
