import SwiftUI

/// 【v1.5.0】外观设置：对齐 5.8.1 Theme（主题色 + 深浅模式）
struct AppearanceView: View {
    @EnvironmentObject private var settings: AppSettingsStore
    private let themes: [(name: String, hex: String, color: Color)] = [
        ("默认", "", .orange),
        ("橘红", "#FF6B35", Color(red: 1.0, green: 0.42, blue: 0.21)),
        ("靛蓝", "#4A6CF7", Color(red: 0.29, green: 0.42, blue: 0.97)),
        ("青绿", "#11A683", Color(red: 0.07, green: 0.65, blue: 0.51)),
        ("玫红", "#E0457B", Color(red: 0.88, green: 0.27, blue: 0.48)),
        ("紫罗兰", "#8E5BD6", Color(red: 0.56, green: 0.36, blue: 0.84))
    ]

    var body: some View {
        Form {
            Section("主题色") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 60))], spacing: 14) {
                    ForEach(themes, id: \.name) { t in
                        Button {
                            settings.setAccent(t.hex)
                        } label: {
                            VStack(spacing: 6) {
                                ZStack {
                                    Circle().fill(t.color).frame(width: 40, height: 40)
                                    if settings.accentHex == t.hex {
                                        Image(systemName: "checkmark").foregroundColor(.white)
                                    }
                                }
                                Text(t.name).font(.caption2).foregroundColor(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            }

            Section("显示模式") {
                Picker("外观", selection: Binding(
                    get: { settings.colorScheme },
                    set: { settings.setColorScheme($0) }
                )) {
                    Text("跟随系统").tag(0)
                    Text("浅色").tag(1)
                    Text("深色").tag(2)
                }
                .pickerStyle(.segmented)
            }
        }
        .navigationTitle("外观")
    }
}

/// 【v1.5.0】关于 / 公告：对齐 5.8.1 Notices / Updater / LogPageScreen
struct AboutView: View {
    @EnvironmentObject private var registry: SourceRegistry
    var body: some View {
        Form {
            Section {
                HStack {
                    Image(systemName: "headphones.circle.fill").font(.system(size: 44)).foregroundColor(.orange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("听书").font(.title3.bold())
                        Text("版本 1.2.0").font(.caption).foregroundColor(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
            Section("本次更新") {
                Text("• 书架页完整对齐官方：顶部二级 tab（书架/最近播放/书签/已下载）\n• 分类管理：新建 / 重命名 / 删除 / 移动到分类\n• 官方书籍行：播者·来源 + 橙红集数进度 + 右侧播放按钮\n• 发现页：作者·播者 + 状态（全集完结/更新至N集）、实心分类胶囊\n• 真实封面（按源脚本 Referer 抓取，对齐 CoverScraper）\n• 搜索页：源筛选 / 结果统计 / 需验证标记\n• 主 Tab：书架/发现/搜索/插件/设置\n• 下载/本地/统计/电台/单书设置/选集/主题/账号")
                    .font(.caption).foregroundColor(.secondary)
            }
            Section("功能说明") {
                Text("本插件对齐 ssts 5.8.1 的听书界面，源插件体系移植自 whykang/ssts。仅做听书内容管理；网盘、云同步、系统朗读、MCP、换图标等依赖独立 App 系统权限的功能不在插件范围内。")
                    .font(.caption).foregroundColor(.secondary)
            }
            Section("调试") {
                NavigationLink {
                    LogPageView()
                } label: {
                    Label("运行日志（\(registry.logs.count)）", systemImage: "doc.text.magnifyingglass")
                }
            }
        }
        .navigationTitle("关于")
    }
}

private struct LogPageView: View {
    @EnvironmentObject private var registry: SourceRegistry
    var body: some View {
        List {
            if registry.logs.isEmpty {
                Text("暂无日志").foregroundColor(.secondary)
            } else {
                ForEach(registry.logs, id: \.self) { line in
                    Text(line).font(.caption2).monospaced().textSelection(.enabled)
                }
            }
        }
        .navigationTitle("运行日志")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("清空") { registry.clearLogs() }
            }
        }
    }
}
