import SwiftUI
import UniformTypeIdentifiers

/// 插件页：导入/删除/启用 ssts ZIP 源插件，查看日志（对齐 ssts 的插件页）
struct PluginsView: View {
    @EnvironmentObject private var registry: SourceRegistry
    @State private var showFileImporter = false
    @State private var showURLImport = false
    @State private var urlString = ""
    @State private var logMessages: [String] = []
    @State private var message = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { showFileImporter = true } label: {
                        Label("从文件导入 ZIP 插件", systemImage: "square.and.arrow.down")
                    }
                    Button { showURLImport = true } label: {
                        Label("从网址导入", systemImage: "link")
                    }
                } footer: {
                    Text("兼容 whykang/ssts 的四端通用 ZIP 插件包（manifest.json + JS）")
                }

                Section("已安装插件（\(registry.installed.count)）") {
                    ForEach(registry.installed) { plugin in
                        PluginRow(plugin: plugin)
                    }
                    if registry.installed.isEmpty { Text("尚未安装插件").foregroundColor(.secondary) }
                }

                Section("源（\(registry.allSources.count)）") {
                    ForEach(registry.allSources, id: \.id) { source in
                        Toggle(isOn: Binding(
                            get: { !registry.disabledSourceIDs.contains(source.id) },
                            set: { registry.setSource(source.id, enabled: $0) }
                        )) {
                            VStack(alignment: .leading) {
                                Text(source.name)
                                Text(source.group).font(.caption2).foregroundColor(.secondary)
                            }
                        }
                    }
                    if registry.allSources.isEmpty { Text("导入插件后这里会显示源").foregroundColor(.secondary) }
                }

                if !logMessages.isEmpty {
                    Section("调试日志") {
                        ForEach(logMessages, id: \.self) { line in
                            Text(line).font(.caption2).monospaced()
                        }
                    }
                }
            }
            .navigationTitle("插件")
            .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.zip]) { result in
                switch result {
                case .success(let url):
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                    do {
                        let pkg = try registry.install(zipURL: url)
                        message = "已导入 \(pkg.name) v\(pkg.version)，\(pkg.scripts.count) 个脚本"
                        appendLog("✅ \(message)")
                    } catch { message = "导入失败：\(error.localizedDescription)"; appendLog("❌ \(message)") }
                case .failure(let err): message = "选择失败：\(err.localizedDescription)"
                }
            }
            .alert("导入结果", isPresented: Binding(get: { !message.isEmpty }, set: { message = $0 ? message : "" })) {
                Button("好") { message = "" }
            } message: { Text(message) }
            .sheet(isPresented: $showURLImport) { URLImportSheet(urlString: $urlString) { importRemote() } }
            .onAppear { installLogHook() }
        }
    }

    private func importRemote() {
        guard let url = URL(string: urlString) else { message = "网址无效"; return }
        Task {
            do {
                let pkg = try await registry.install(remoteURL: url)
                await MainActor.run { message = "已导入 \(pkg.name) v\(pkg.version)"; appendLog("✅ \(message)") }
            } catch { await MainActor.run { message = "导入失败：\(error.localizedDescription)" } }
        }
    }

    private func installLogHook() {
        // 把引擎日志收集到页面（引擎 log/toast 回调）
        for engine in registry.engines {
            engine.onLog = { line in appendLog(line) }
        }
    }

    private func appendLog(_ line: String) {
        logMessages.append(line)
        if logMessages.count > 200 { logMessages.removeFirst() }
    }
}

struct URLImportSheet: View {
    @Binding var urlString: String
    let onImport: () -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section("插件 ZIP 直链") {
                    TextField("https://.../Sources-v5.7.zip", text: $urlString)
                        .textInputAutocapitalization(.never).keyboardType(.URL)
                }
                Section {
                    Button("导入") { onImport(); dismiss() }.disabled(urlString.isEmpty)
                }
            }
            .navigationTitle("从网址导入")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
        .presentationDetents([.medium])
    }
}

/// 单个已安装插件行：拆成独立视图，降低 SwiftUI 类型检查复杂度
private struct PluginRow: View {
    @EnvironmentObject private var registry: SourceRegistry
    let plugin: InstalledPlugin
    @State private var confirmDelete = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(plugin.name).font(.headline)
                Spacer()
                // 显式删除按钮：避免用户只依赖隐藏的左滑手势而以为"不能删除"
                Button(role: .destructive) { confirmDelete = true } label: {
                    Image(systemName: "trash").imageScale(.medium)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("卸载 \(plugin.name)")
            }
            if !plugin.pluginDescription.isEmpty {
                Text(plugin.pluginDescription)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Text("文件：\(plugin.fileName)")
                .font(.caption2)
                .foregroundColor(.secondary)
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                registry.uninstall(plugin)
            } label: {
                Label("卸载", systemImage: "trash")
            }
        }
        .alert("确认卸载", isPresented: $confirmDelete) {
            Button("取消", role: .cancel) {}
            Button("卸载", role: .destructive) { registry.uninstall(plugin) }
        } message: {
            Text("卸载“\(plugin.name)”后，该插件提供的所有书源将从发现页移除。此操作不可撤销。")
        }
    }
}
