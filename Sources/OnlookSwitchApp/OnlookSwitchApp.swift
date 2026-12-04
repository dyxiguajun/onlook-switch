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
        .defaultSize(width: 460, height: 470)
    }
}

private struct SwitcherView: View {
    private let catalog = InstanceCatalog()
    @State private var profiles: [CodexProfile] = []
    @State private var selection: CodexProfile.ID?
    @State private var error: String?
    @State private var busy = false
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
                    Text("选择一个已绑定账号的 Cockpit Codex 实例。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(action: refresh) {
                    Label("刷新实例", systemImage: "arrow.clockwise")
                        .labelStyle(.iconOnly)
                }
                .help("刷新 Cockpit 实例")
                .disabled(busy)
            }

            if profiles.isEmpty {
                ContentUnavailableView("没有可选实例", systemImage: "person.crop.circle.badge.plus",
                    description: Text("在 Cockpit 的 Codex 多开管理中绑定账号，然后刷新。"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $selection) {
                    ForEach(profiles) { profile in
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(profile.name)
                                if let reason = profile.unavailableReason {
                                    Text(reason).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if lastLaunchedProfileID == profile.id {
                                Text("上次启动").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 5)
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
                Spacer()
                Button("切换并重开 Onlook", action: apply)
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || selected == nil || selected?.unavailableReason != nil)
            }
        }
        .padding(22)
        .frame(minWidth: 430, minHeight: 420)
        .onAppear(perform: refresh)
    }

    private func refresh() {
        error = nil
        completion = nil
        do {
            profiles = try catalog.load()
            if !profiles.contains(where: { $0.id == selection }) { selection = nil }
        } catch {
            profiles = []
            selection = nil
            self.error = error.localizedDescription
        }
    }

    private func apply() {
        guard !busy, let profile = selected else { return }
        busy = true
        error = nil
        completion = nil
        Task { @MainActor in
            defer {
                busy = false
                progress = nil
            }
            do {
                let restart = OnlookRestart(lifecycle: WorkspaceOnlook(), profiles: catalog.load)
                _ = try await restart.apply(profile) { phase in
                    progress = phase == .quitting ? "正在等待 Onlook 退出…" : "正在打开 Onlook…"
                }
                lastLaunchedProfileID = profile.id
                completion = "已用「\(profile.name)」的 Codex 配置打开 Onlook。"
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
