import SwiftUI
import OnlookSwitchCore

struct ProviderView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var saved: [APIProfile] = []
    @State private var local = true
    private static let localAddress = "http://127.0.0.1:55546/v1"
    @State private var address = Self.localAddress
    @State private var key = ""
    @State private var model = ""
    @State private var models: [APIEndpoint.Model] = []
    @State private var notice = ""
    @State private var working = false
    @State private var confirm: APIProfile?
    @State private var remove: APIProfile?
    let launch: (APIProfile) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("API 供应商", systemImage: "network").font(.title2.bold())
            if !saved.isEmpty {
                Text("已保存的连接").font(.headline)
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(saved) { item in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(item.model).bold().lineLimit(1)
                                    Text(item.address).foregroundStyle(.secondary).font(.caption).lineLimit(1).truncationMode(.middle)
                                }.help(item.address + " · " + item.id)
                                Spacer()
                                Button("使用") { confirm = item }
                                Button { remove = item } label: { Image(systemName: "trash") }.help("移到废纸篓")
                            }
                        }
                    }
                }.frame(height: min(120, CGFloat(saved.count * 46)))
                Divider()
            }
            Picker("连接方式", selection: $local) {
                Text("Cockpit 本机池").tag(true)
                Text("自定义供应商").tag(false)
            }.pickerStyle(.segmented).labelsHidden()
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                GridRow { Text("API 地址"); TextField("https://example.com/v1", text: $address) }
                GridRow { Text("API Key"); SecureField("输入对应服务的密钥", text: $key) }
                GridRow { Text("协议"); Text("OpenAI Responses · 流式 SSE").foregroundStyle(.secondary) }
                GridRow {
                    Text("模型 ID")
                    HStack {
                        TextField("手动输入或从列表选择", text: $model)
                        if !models.isEmpty {
                            Menu("选择") {
                                ForEach(models) { entry in Button(entry.id) { model = entry.id } }
                            }.fixedSize()
                        }
                        Button("获取模型", action: discover).disabled(key.isEmpty || address.isEmpty)
                    }
                }
            }.textFieldStyle(.roundedBorder)
            if let chosen = models.first(where: { $0.id == model }) {
                Text(chosen.features.isEmpty ? "服务没有声明能力；需支持 Responses 和工具调用。" : "服务声明：" + chosen.features.joined(separator: " · "))
                    .lineLimit(2).font(.caption).foregroundStyle(.secondary)
            }
            if working { ProgressView().controlSize(.small) }
            if !notice.isEmpty { Text(notice).font(.callout).foregroundStyle(.secondary) }
            Text(local ? "开启 Cockpit 原生 API 服务，核对端口并填写池密钥。服务运行期间才能调用。" : "无需 Cockpit。仅使用可信地址，模型列表不保证支持 Agent 工具。")
                .font(.callout)
            Text("保存会将密钥以明文写入独立 Codex 目录的 auth.json（仅本用户可读写）。使用后，项目内容和工具结果可能发送至所选服务并计费。")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("保存连接", action: save).buttonStyle(.borderedProminent)
                    .disabled(key.isEmpty || model.isEmpty || address.isEmpty)
            }
        }
        .padding(22).frame(width: 530).disabled(working).interactiveDismissDisabled(working)
        .onAppear { saved = APIProfile.saved() }
        .onChange(of: local) { _, value in address = value ? Self.localAddress : ""; key = "" }
        .onChange(of: address) { _, _ in key = ""; model = ""; models = []; notice = "" }
        .onChange(of: key) { _, _ in models = []; notice = "" }
        .alert("切换并重开 Onlook？", isPresented: shown($confirm), presenting: confirm) { item in
            Button("取消", role: .cancel) {}
            Button("切换并重开") { dismiss(); launch(item) }
        } message: { item in
            Text("模型：\(item.model)\n地址：\(item.address)\n将停止 Onlook 管理的预览。请确认此服务可信，并在新对话中选择 ChatGPT Agent。")
        }
        .alert("移除独立 API 目录？", isPresented: shown($remove), presenting: remove) { item in
            Button("取消", role: .cancel) {}
            Button("移到废纸篓", role: .destructive) {
                do {
                    guard WorkspaceOnlook().runningProcessIDs().isEmpty else { notice = "请先退出 Onlook 再移除连接。"; return }
                    try FileManager.default.trashItem(at: item.home, resultingItemURL: nil)
                    saved = APIProfile.saved()
                    notice = "已移到废纸篓；清空后才会删除密钥文件。"
                } catch { notice = "无法移除该连接。" }
            }
        } message: { item in Text("将移动 \(item.address) 的 \(item.model) 配置、密钥和此目录内的会话记录。") }
    }

    private func shown(_ item: Binding<APIProfile?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }

    private func discover() {
        working = true
        models = []
        notice = ""
        Task {
            defer { working = false }
            do {
                models = try await APIEndpoint(address: address, key: key, localOnly: local).models()
                model = models.first?.id ?? ""
                notice = "已获取 \(models.count) 个模型。"
            } catch { notice = error.localizedDescription }
        }
    }

    private func save() {
        do {
            let endpoint = try APIEndpoint(address: address, key: key, localOnly: local)
            let item = try endpoint.install(model: model, under: APIProfile.root)
            key = ""
            model = ""
            saved.insert(item, at: 0)
        } catch { notice = error.localizedDescription }
    }
}
