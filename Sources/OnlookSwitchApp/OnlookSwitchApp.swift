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
        .defaultSize(width: 604, height: 580)
    }
}

private struct SwitcherView: View {
    private let catalog = InstanceCatalog()
    @State private var profiles: [CodexProfile] = []
    @State private var selection: CodexProfile.ID?
    @State private var error: String?
    @State private var busy = false
    @State private var refreshing = true
    @State private var refreshID = 0
    @State private var agents: OnlookAgents?
    @State private var showProviders = false
    @State private var queryProfile: CodexProfile?
    @State private var progress: String?
    @State private var completion: String?
    @AppStorage("lastLaunchedProfileID") private var lastLaunchedProfileID = ""

    private var selected: CodexProfile? { profiles.first { $0.id == selection } }

    private var canAct: Bool { !busy && selected != nil && selected?.unavailableReason == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable().frame(width: 54, height: 54).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Onlook 账号切换").font(.title2.bold())
                    Label(agents?.summary ?? (refreshing ? "正在检查 Onlook 后端…" : "后端未确认，请刷新"), systemImage: "waveform.path.ecg")
                        .font(.callout).foregroundStyle(.secondary)
                        .lineLimit(2).help(agents?.summary ?? "")
                }
                Spacer(minLength: 4)
                Button { showProviders = true } label: {
                    Label("API 供应商", systemImage: "network")
                }.disabled(busy)
                Button { refresh(clearMessage: true) } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                .keyboardShortcut("r").disabled(busy || refreshing)
                .help("重新检测后端并读取本地缓存，不联网（⌘R）")
            }

            VStack(spacing: 0) {
                HStack(spacing: 16) {
                    Text("Codex 实例 · \(profiles.count)")
                    Spacer(minLength: 0)
                    ForEach(["短周期剩余", "长周期剩余"], id: \.self) { title in
                        Text(title).frame(width: 85, alignment: .leading)
                    }
                }
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, 24).padding(.vertical, 10)
                .background(Color.primary.opacity(0.035))
                Divider()
                if profiles.isEmpty {
                    Group {
                        if refreshing {
                            ProgressView("正在读取实例…").controlSize(.small)
                        } else {
                            ContentUnavailableView("没有可选实例", systemImage: "person.crop.circle.badge.plus",
                                description: Text("可直接添加 API 供应商，或在 Cockpit 中绑定实例后刷新。"))
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(selection: $selection) {
                        ForEach(profiles) { profile in
                            ProfileRow(profile: profile, observed: agents?.profileID == profile.id,
                                       lastLaunched: lastLaunchedProfileID == profile.id)
                                .listRowInsets(EdgeInsets(top: 11, leading: 16, bottom: 11, trailing: 16))
                                .tag(profile.id)
                        }
                    }
                    .listStyle(.plain).scrollContentBackground(.hidden)
                    .disabled(busy).accessibilityLabel("Cockpit Codex 实例")
                }
            }
            .frame(minHeight: 155)
            .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 12))
            .clipShape(.rect(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary) }

            if let error {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red)
            } else if let progress {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text(progress) }
            } else if let completion {
                Label(completion, systemImage: "checkmark.circle").foregroundStyle(.secondary)
            }

            HStack(alignment: .top, spacing: 7) {
                Image(systemName: "info.circle")
                Text("重开将停止 Onlook 管理的预览，不影响独立终端。不同实例的上下文独立，原聊天可能需要新开一轮。")
                    .fixedSize(horizontal: false, vertical: true)
            }.font(.footnote).foregroundStyle(.secondary)

            HStack {
                Button { queryProfile = selected } label: {
                    Label("查询登录与实时额度", systemImage: "bolt.horizontal.circle")
                }
                .help("使用所选目录的 Codex 登录向服务端查询")
                Spacer()
                Button("切换并重开 Onlook", action: apply).buttonStyle(.borderedProminent)
            }
            .controlSize(.large).disabled(!canAct)
        }
        .padding(20)
        .frame(minWidth: 500, minHeight: 460)
        .sheet(isPresented: $showProviders) {
            ProviderView { item in
                start(item.profile, using: OnlookRestart(lifecycle: WorkspaceOnlook(), profiles: item.validated))
            }
        }
        .sheet(item: $queryProfile) { profile in
            CodexStatusView(profile: profile, catalog: catalog)
        }
        .task(id: refreshID) {
            guard !busy else { return }
            refreshing = true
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
                self.error = completion == nil ? error.localizedDescription : nil
            }
            agents = nil
            let providers = await Task.detached { APIProfile.saved().map(\.profile) }.value
            let observation = await OnlookAgents.observe(profiles: profiles + providers)
            guard !Task.isCancelled, !busy else { return }
            refreshing = false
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
        start(profile, using: OnlookRestart(lifecycle: WorkspaceOnlook(), catalog: catalog))
    }

    private func start(_ profile: CodexProfile, using restart: OnlookRestart) {
        guard !busy else { return }
        busy = true
        refreshing = false
        agents = nil
        refreshID += 1
        error = nil
        completion = nil
        Task { @MainActor in
            defer {
                busy = false
                progress = nil
            }
            do {
                _ = try await restart.apply(profile) { phase in
                    progress = phase == .quitting ? "正在等待 Onlook 退出…" : "正在打开 Onlook…"
                }
                lastLaunchedProfileID = profile.id
                refreshID += 1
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
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "bolt.horizontal.circle.fill").font(.largeTitle).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(profile.name) · 实时查询").font(.title3.bold()).lineLimit(2)
                    Text(profile.home.path).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).help(profile.home.path)
                }
            }
            Divider()
            if let status {
                LabeledContent("Codex 登录", value: status.login).textSelection(.enabled)
                if let quota = status.quota {
                    HStack(spacing: 20) {
                        QuotaMeter(title: "5 小时", remaining: quota.shortRemaining, expanded: true)
                        QuotaMeter(title: "7 天", remaining: quota.longRemaining, expanded: true)
                    }
                    .padding(14).background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
                    Text("查询于 \(quota.observedAt.formatted(date: .abbreviated, time: .standard))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let note = status.quotaNote { Label(note, systemImage: "info.circle").foregroundStyle(.secondary) }
            } else if let failure {
                Label(failure, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
            } else {
                ProgressView("正在向 Codex 查询…").controlSize(.small)
                    .frame(maxWidth: .infinity, minHeight: 80)
            }
            HStack {
                if status != nil || failure != nil {
                    Button("重新查询") { status = nil; failure = nil; attempt += 1 }
                }
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(22).frame(width: 440)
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
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(profile.name).font(.body.weight(.semibold)).lineLimit(1).help(profile.name)
                        if let plan = profile.planType, !plan.isEmpty {
                            Text(plan.uppercased()).font(.caption2.weight(.bold)).lineLimit(1)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(.quaternary, in: Capsule())
                        }
                    }
                    if let email = profile.accountEmail {
                        Text(email).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle).help(email)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                QuotaMeter(title: "短周期", remaining: profile.quota?.shortRemaining)
                QuotaMeter(title: "长周期", remaining: profile.quota?.longRemaining)
            }
            HStack(spacing: 10) {
                if observed {
                    Label("Codex 后端目录", systemImage: "link").fontWeight(.semibold)
                        .help("检测到 Onlook 的 Codex 后端正在使用该目录，登录信息请单独查询。")
                }
                if lastLaunched { Label("上次启动", systemImage: "clock.arrow.circlepath").foregroundStyle(.secondary) }
                Spacer(minLength: 0)
                if let quota = profile.quota {
                    Text("缓存 \(quota.observedAt, format: .dateTime.month().day().hour().minute())")
                        .foregroundStyle(.secondary).help("Cockpit 记录额度的时间，并非实时查询")
                } else {
                    Text("暂无额度缓存").foregroundStyle(.secondary)
                }
            }.font(.caption2)
            if let reason = profile.unavailableReason {
                Label(reason, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
    }
}

private struct QuotaMeter: View {
    let title: String
    let remaining: Int?
    var expanded = false

    private var tint: Color {
        switch remaining ?? 0 {
        case 0...20: .red
        case 21...60: .orange
        default: .teal
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if expanded { Text(title).font(.callout).foregroundStyle(.secondary); Spacer() }
                Text(remaining.map { "\($0)%" } ?? "—")
                    .font(expanded ? .title2.bold() : .body.weight(.semibold)).monospacedDigit()
            }
            GeometryReader { geometry in
                Capsule().fill(.primary.opacity(0.12))
                if let remaining {
                    Capsule().fill(tint).frame(width: geometry.size.width * CGFloat(remaining) / 100)
                }
            }.frame(height: expanded ? 7 : 5)
        }
        .frame(width: expanded ? nil : 85)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(remaining.map { "剩余 \($0)%" } ?? "暂无数据")
    }
}
