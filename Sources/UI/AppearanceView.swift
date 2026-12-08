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
                        Text("版本 1.1.2").font(.caption).foregroundColor(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
            Section("本次更新") {
                Text("• v1.1.2：已下载页对齐官方——只显示主动下载的章节(书名+章节名)，播放缓存不再混入；搜索页加版本水印\n• v1.1.1：搜索页对齐官方——大标题\"搜索\" + 按源白色圆角卡片分组(带>箭头) + 需验证警示条 + 恢复简介/调大封面\n• v1.4.0：播放封面兜底搜索(修复\"第\"字占位) + 选集分段/已听完/听至进度 + 详情页更多菜单\n• v1.4.0：更换封面/刷新章节/搜索其它源/书签/下载全部/按区间下载\n• v1.3.0：收听统计近 7 天柱状图 + 播放页封面光晕 + 点击放大\n• 自动播放下一集 / 上一集下一集 / 片头片尾 / 续播回退 / 跳过静音\n• 书架二级 tab（书架/最近播放/书签/已下载）+ 分类管理\n• 详情页对齐官方：开始播放 / 作者演播状态 / 来源胶囊 / 分段标签 / 每集下载\n• 发现页：作者·播者 + 状态、实心分类胶囊\n• 真实封面（多 Referer 重试 + 搜索兜底，对齐 CoverScraper）\n• 搜索页：源筛选 / 结果统计 / 需验证标记 / 搜索历史\n• 迷你播放条悬浮避让底部页签\n• 下载/本地文件/电台/账号/外观/单书设置/选集")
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
