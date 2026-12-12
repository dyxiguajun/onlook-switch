import AppKit
import OnlookSwitchCore
import SwiftUI

@main
struct OnlookSwitchApp: App {
    var body: some Scene {
        Window("Onlook 账号切换", id: "switcher") {
            SwitcherView()
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 570, height: 610)
    }
}

private struct SwitcherView: View {
    private let catalog = InstanceCatalog()
    @State private var profiles: [CodexProfile] = []
    @State private var selection: CodexProfile.ID?
    @State private var error: String?
    @State private var busy = false
    @State private var refreshID = 0
    @State private var agents: OnlookAgents?
    @State private var queryProfile: CodexProfile?
    @State private var progress: String?
    @State private var completion: String?
    @AppStorage("lastLaunchedProfileID") private var lastLaunchedProfileID = ""

    private var selected: CodexProfile? { profiles.first { $0.id == selection } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "arrow.left.arrow.right.circle.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Onlook 账号切换").font(.title2.weight(.semibold))
                    Text(agents?.summary ?? "正在检查 Onlook 后端…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(action: { refresh(clearMessage: true) }) {
                    Label("刷新实例与额度", systemImage: "arrow.clockwise")
                        .labelStyle(.iconOnly)
                }
                .help("重新读取 Cockpit 的实例和额度缓存")
                .disabled(busy)
            }

            if profiles.isEmpty {
                ContentUnavailableView("没有可选实例", systemImage: "person.crop.circle.badge.plus",
                    description: Text("在 Cockpit 的 Codex 多开管理中绑定账号，然后刷新。"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $selection) {
                    ForEach(profiles) { profile in
                        ProfileRow(profile: profile, observed: agents?.profileID == profile.id,
                                   lastLaunched: lastLaunchedProfileID == profile.id)
                            .padding(.vertical, 7)
                        .tag(profile.id)
                    }
                }
                .listStyle(.inset)
                .frame(minHeight: 140)
                .disabled(busy)
                .accessibilityLabel("Cockpit Codex 实例")
            }

            if let error {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red)
            } else if let progress {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(progress)
                }
            } else if let completion {
                Label(completion, systemImage: "checkmark.circle").foregroundStyle(.secondary)
            }

            Divider()
            Text("重开会停止 Onlook 管理的预览。独立终端里的服务器可继续运行。不同实例的 Codex 模型上下文各自保存，切换后原聊天可能需要新开一轮。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Button("查询登录与实时额度") { queryProfile = selected }
                    .disabled(busy || selected == nil || selected?.unavailableReason != nil)
                    .help("使用所选目录的 Codex 登录向服务端查询")
                Spacer()
                Button("切换并重开 Onlook", action: apply)
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || selected == nil || selected?.unavailableReason != nil)
            }
        }
        .padding(22)
        .frame(minWidth: 500, minHeight: 460)
        .sheet(item: $queryProfile) { profile in
            CodexStatusView(profile: profile, catalog: catalog)
        }
        .task(id: refreshID) {
            guard !busy else { return }
            do {
                let rows = try await catalog.refresh()
                guard !Task.isCancelled, !busy else { return }
                profiles = rows
                if !rows.contains(where: { $0.id == selection }) { selection = nil }
                error = nil
            } catch {
                guard !Task.isCancelled, !busy else { return }
                profiles = []
                selection = nil
                self.error = error.localizedDescription
            }
            agents = nil
            let observation = await OnlookAgents.observe(profiles: profiles)
            guard !Task.isCancelled, !busy else { return }
            agents = observation
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
    }

    private func refresh(clearMessage: Bool = false) {
        guard !busy else { return }
        if clearMessage { completion = nil }
        refreshID += 1
    }

    private func apply() {
        guard !busy, let profile = selected else { return }
        busy = true
        refreshID += 1
        error = nil
        completion = nil
        Task { @MainActor in
            var launched = false
            defer {
                busy = false
                progress = nil
                if launched { refreshID += 1 }
            }
            do {
                let restart = OnlookRestart(lifecycle: WorkspaceOnlook(), catalog: catalog)
                _ = try await restart.apply(profile) { phase in
                    progress = phase == .quitting ? "正在等待 Onlook 退出…" : "正在打开 Onlook…"
                }
                lastLaunchedProfileID = profile.id
                launched = true
                completion = "已用「\(profile.name)」的 Codex 配置打开 Onlook。"
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}


private struct CodexStatusView: View {
    let profile: CodexProfile
    let catalog: InstanceCatalog
    @Environment(\.dismiss) private var dismiss
    @State private var attempt = 0
    @State private var status: CodexStatus?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(profile.name) · Codex 登录与额度").font(.headline)
            Text(profile.home.path).font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle).help(profile.home.path)
            if let status {
                LabeledContent("目录内的登录", value: status.login)
                if let quota = status.quota {
                    HStack(spacing: 18) {
                        if let short = quota.shortRemaining { QuotaMeter(title: "短周期", remaining: short) }
                        if let long = quota.longRemaining { QuotaMeter(title: "长周期", remaining: long) }
                    }
                    Text("查询于 \(quota.observedAt.formatted(date: .abbreviated, time: .standard))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let note = status.quotaNote { Text(note).foregroundStyle(.secondary) }
            } else if let failure {
                Label(failure, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
            } else {
                ProgressView("正在向 Codex 查询…").controlSize(.small)
            }
            HStack {
                if status != nil || failure != nil {
                    Button("重新查询") { status = nil; failure = nil; attempt += 1 }
                }
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(minWidth: 360, idealWidth: 440)
        .task(id: attempt) {
            do {
                try await catalog.checked(profile)
                try Task.checkCancellation()
                let result = try await CodexStatus.read(home: profile.home)
                try await catalog.checked(profile)
                try Task.checkCancellation()
                status = result
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }
}

private struct ProfileRow: View {
    let profile: CodexProfile
    let observed: Bool
    let lastLaunched: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Text(profile.name).font(.body.weight(.semibold))
                if let plan = profile.planType, !plan.isEmpty {
                    Text(plan.uppercased())
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                }
                Spacer(minLength: 4)
                if observed {
                    Label("Codex 后端目录", systemImage: "link")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if lastLaunched {
                    Text("上次启动").font(.caption).foregroundStyle(.secondary)
                }
            }

            if let email = profile.accountEmail {
                Text(email)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            if let quota = profile.quota {
                HStack(spacing: 18) {
                    if let short = quota.shortRemaining {
                        QuotaMeter(title: "短周期", remaining: short)
                    }
                    if let long = quota.longRemaining {
                        QuotaMeter(title: "长周期", remaining: long)
                    }
                    Spacer(minLength: 0)
                    Text("缓存 \(quota.observedAt, format: .dateTime.month().day().hour().minute())")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .help("Cockpit 记录额度的时间")
                        .accessibilityLabel("额度缓存时间")
                        .accessibilityValue(Text(quota.observedAt, format: .dateTime.month().day().hour().minute()))
                }
            } else {
                Text("暂无额度缓存").font(.caption).foregroundStyle(.secondary)
            }

            if let reason = profile.unavailableReason {
                Text(reason).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct QuotaMeter: View {
    let title: String
    let remaining: Int

    private var tint: Color {
        switch remaining {
        case 0...20: .red
        case 21...60: .orange
        default: .green
        }
    }

    var body: some View {
        HStack(spacing: 5) {
            Text(title).foregroundStyle(.secondary)
            ProgressView(value: Double(remaining), total: 100)
                .progressViewStyle(.linear)
                .tint(tint)
                .frame(width: 38)
                .accessibilityHidden(true)
            Text("\(remaining)%")
                .monospacedDigit()
        }
        .font(.caption)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue("剩余 \(remaining)%")
    }
}
