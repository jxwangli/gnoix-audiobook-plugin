import SwiftUI
import UIKit
import GnoixPluginKit

/// 【v1.1.39】设置页：按 5.8.1 SettingsScreen 重做——可折叠分组卡片。
/// 首屏 9 个分组的标题/顺序/副标题摘要与 5.8.1 完全一致（默认全部折叠，点按展开），
/// 视觉对齐官方的「圆角白卡片 + 标题 + 灰色摘要 + 右侧下拉箭头」：
///   听书统计 / 外观 / 播放 / 搜索 / 内置源 / 电子书朗读 / 网盘 / 云同步 / MCP 插件开发
/// 框架限制组（电子书朗读/网盘/云同步/MCP）展开后给出明确说明，不虚报功能；
/// 插件特有功能（账号/书签/下载管理/数据/关于）作为附加分组附在末尾，保证入口不丢。
/// 【v1.1.39】修复「最下面几个设置点不开」：改为每个卡片自持 @State isExpanded，
/// 不再让 14 个卡片共享 @State expanded: Set<String> 的 @Binding（滚动到底部后
/// 点击触发 withAnimation 改共享集合→body 重算→LazyVStack 重建 cell→手势被吞）；
/// 同时 LazyVStack 改 VStack，跳转行改为整行可点的 SettingNavRow。
struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettingsStore
    @EnvironmentObject private var registry: SourceRegistry
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var bookmarks: BookmarksStore
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var stats: ListenStatsStore   // 【v1.1.38】听书统计摘要
    @State private var showClearConfirm = false
    @State private var showClearRecordsConfirm = false
    @State private var cacheSize: Double = 0
    @State private var isProbing = false
    @State private var probeResults: [SourceRegistry.ProbeResult] = []

    /// 对齐 5.8.1「听书统计」副标题：今天 X 分钟 · 累计 Y 小时 Z 分
    private var statsSubtitle: String {
        let todayMin = Int(stats.todaySeconds) / 60
        let total = Int(stats.totalSeconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        return "今天 \(todayMin) 分钟 · 累计 \(h) 小时 \(m) 分"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    // 1. 听书统计
                    SettingGroupCard(title: "听书统计", subtitle: statsSubtitle) {
                        statsContent
                    }
                    // 2. 外观
                    SettingGroupCard(title: "外观",
                                     subtitle: "主题、强调色、应用图标、底部标签顺序") {
                        appearanceContent
                    }
                    // 3. 播放
                    SettingGroupCard(title: "播放",
                                     subtitle: "自动下一集、打开即播、预缓存、定时渐弱、跳过静音、…") {
                        playbackContent
                    }
                    // 4. 搜索
                    SettingGroupCard(title: "搜索",
                                     subtitle: "同时搜索的源、超时") {
                        searchContent
                    }
                    // 5. 内置源
                    SettingGroupCard(title: "内置源",
                                     subtitle: "我的电台、本地文件") {
                        builtinContent
                    }
                    // 6. 电子书朗读（框架限制）
                    SettingGroupCard(title: "电子书朗读",
                                     subtitle: "电子书文件夹、朗读引擎、声音、语速、净化、词典、分章规则") {
                        limitNote("EPUB 全屏阅读器与系统/Edge 朗读需要独立 App 的文档排版引擎与系统朗读权限，宿主插件框架未开放，故插件内不可用。")
                    }
                    // 7. 网盘（框架限制）
                    SettingGroupCard(title: "网盘",
                                     subtitle: "夸克、百度、阿里、115、天翼、WebDAV") {
                        limitNote("网盘 OAuth、WebDAV / SMB 需要系统 Cookie 共享、文件提供者与协议栈权限，宿主插件框架未开放，故插件内不可用。听书源仍可通过「插件」页导入。")
                    }
                    // 8. 云同步（框架限制）
                    SettingGroupCard(title: "云同步",
                                     subtitle: "未开启") {
                        limitNote("云同步依赖官方服务端账号体系，插件内未开启。你的书架、播放记录与书签均保存在本机。")
                    }
                    // 9. MCP 插件开发（框架限制）
                    SettingGroupCard(title: "MCP 插件开发",
                                     subtitle: "局域网连接 AI、调试和安装插件") {
                        limitNote("MCP 需独立进程监听局域网端口，宿主插件框架仅开放受限能力，故插件内不可用。调试信息可在末尾「关于与更新」的运行日志中查看。")
                    }

                    // —— 以下为插件必需功能，保证入口不丢 ——
                    SettingGroupCard(title: "账号与登录",
                                     subtitle: "书源账号、网页验证") {
                        SettingNavRow(title: "账号与登录", icon: "person.crop.circle") { AccountsView() }
                    }
                    SettingGroupCard(title: "书签与下载管理",
                                     subtitle: "书签、已下载、缓存上限") {
                        SettingNavRow(title: "书签", icon: "bookmark") { BookmarksView() }
                        Divider().padding(.leading, 16)
                        SettingNavRow(title: "下载管理", icon: "square.and.arrow.down") { DownloadsView() }
                        Divider().padding(.leading, 16)
                        SettingRow {
                            Picker("缓存上限", selection: Binding(get: { settings.cacheLimitMB },
                                                               set: settings.setCacheLimit)) {
                                Text("不限").tag(0)
                                Text("100 MB").tag(100)
                                Text("500 MB").tag(500)
                                Text("1 GB").tag(1000)
                                Text("2 GB").tag(2000)
                            }
                        }
                    }
                    SettingGroupCard(title: "书源健康",
                                     subtitle: "失败统计、一键测活") {
                        healthContent
                    }
                    SettingGroupCard(title: "数据",
                                     subtitle: "清理缓存、删除播放记录") {
                        dataContent
                    }
                    SettingGroupCard(title: "关于与更新",
                                     subtitle: "版本 1.1.39 · 更新说明 · 运行日志") {
                        SettingNavRow(title: "关于与更新说明", icon: "info.circle") { AboutView() }
                        Divider().padding(.leading, 16)
                        SettingRow {
                            Text("版本")
                            Spacer()
                            Text("1.1.39").fontWeight(.semibold).foregroundColor(.orange)
                        }
                    }
                    // 【v1.1.39】调试日志由插件页移入设置页，展开直接查看/清空/复制
                    SettingGroupCard(title: "运行日志",
                                     subtitle: "\(registry.logs.count) 条 · 清空 / 复制全部") {
                        logsContent
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.large)
            .onAppear { cacheSize = settings.cacheUsageMB }
            .alert("确认清理缓存", isPresented: $showClearConfirm) {
                Button("取消", role: .cancel) {}
                Button("清理", role: .destructive) {
                    try? settings.clearCache()
                    cacheSize = settings.cacheUsageMB
                }
            } message: {
                Text("将删除已下载的音频文件，书架、播放记录和书签会保留。")
            }
            .alert("删除播放记录", isPresented: $showClearRecordsConfirm) {
                Button("取消", role: .cancel) {}
                Button("删除", role: .destructive) { library.clearPlaybackRecords() }
            } message: {
                Text("将清除所有收听进度，书架上的书和书签会保留。")
            }
        }
    }

    // —— 1. 听书统计（对齐 5.8.1 ListenStatsCard） ——
    private var statsContent: some View {
        VStack(spacing: 10) {
            SettingRow {
                HStack(spacing: 0) {
                    SettingsStatCell(title: "今日", value: fmtDur(stats.todaySeconds), color: .orange)
                    Divider().frame(height: 36)
                    SettingsStatCell(title: "本周", value: fmtDur(stats.weekSeconds), color: .blue)
                    Divider().frame(height: 36)
                    SettingsStatCell(title: "累计", value: fmtDur(stats.totalSeconds), color: .green)
                }
            }
            Divider().padding(.leading, 16)
            SettingNavRow(title: "完整收听统计", icon: "chart.bar") { StatsView() }
        }
    }

    private func fmtDur(_ t: TimeInterval) -> String {
        let total = Int(t)
        let h = total / 3600
        let m = (total % 3600) / 60
        if h > 0 { return "\(h)小时\(m)分" }
        return "\(m)分钟"
    }

    // —— 2. 外观（对齐 5.8.1 Theme：主题色 / 显示模式 / 播放皮肤） ——
    private var appearanceContent: some View {
        let themes: [(name: String, hex: String, color: Color)] = [
            ("默认", "", .orange),
            ("橘红", "#FF6B35", Color(red: 1.0, green: 0.42, blue: 0.21)),
            ("靛蓝", "#4A6CF7", Color(red: 0.29, green: 0.42, blue: 0.97)),
            ("青绿", "#11A683", Color(red: 0.07, green: 0.65, blue: 0.51)),
            ("玫红", "#E0457B", Color(red: 0.88, green: 0.27, blue: 0.48)),
            ("紫罗兰", "#8E5BD6", Color(red: 0.56, green: 0.36, blue: 0.84))
        ]
        return VStack(spacing: 8) {
            SettingRow {
                VStack(alignment: .leading, spacing: 10) {
                    Text("主题色").font(.subheadline.bold())
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 58))], spacing: 12) {
                        ForEach(themes, id: \.name) { t in
                            Button { settings.setAccent(t.hex) } label: {
                                VStack(spacing: 5) {
                                    ZStack {
                                        Circle().fill(t.color).frame(width: 36, height: 36)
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
                }
            }
            Divider().padding(.leading, 16)
            SettingRow {
                Picker("显示模式", selection: Binding(
                    get: { settings.colorScheme },
                    set: { settings.setColorScheme($0) }
                )) {
                    Text("跟随系统").tag(0)
                    Text("浅色").tag(1)
                    Text("深色").tag(2)
                }
                .pickerStyle(.segmented)
            }
            Divider().padding(.leading, 16)
            SettingRow {
                Picker("播放页皮肤", selection: Binding(
                    get: { settings.playerSkin },
                    set: { settings.setPlayerSkin($0) }
                )) {
                    Text("封面光晕").tag(0)
                    Text("深空蓝").tag(1)
                    Text("暖阳棕").tag(2)
                    Text("墨绿").tag(3)
                }
                .pickerStyle(.segmented)
            }
            SettingRow {
                Text("应用图标、底部标签顺序由宿主 App 管理，插件内不可修改。")
                    .font(.caption2).foregroundColor(.secondary)
            }
        }
    }

    // —— 3. 播放（对齐 5.8.1 播放组） ——
    private var playbackContent: some View {
        VStack(spacing: 0) {
            SettingRow {
                Stepper("默认倍速  \(String(format: "%.1f", settings.defaultSpeed))x",
                        value: Binding(get: { Int(settings.defaultSpeed * 10) },
                                       set: { settings.setSpeed(Float($0) / 10.0) }), in: 5...30)
            }
            rowDivider
            SettingRow {
                Toggle("自动播放下一集", isOn: Binding(get: { settings.autoPlayNext }, set: settings.setAutoNext))
            }
            rowDivider
            SettingRow {
                Toggle("打开应用后自动播放", isOn: Binding(get: { settings.autoPlayOnLaunch }, set: settings.setAutoLaunch))
            }
            rowDivider
            SettingRow {
                Stepper("续播往回退  \(settings.resumeRewind) 秒",
                        value: Binding(get: { settings.resumeRewind }, set: settings.setRewind), in: 0...60, step: 5)
            }
            rowDivider
            SettingRow {
                Stepper("快进步长  \(settings.seekStep) 秒",
                        value: Binding(get: { settings.seekStep }, set: settings.setSeekStep), in: 5...60, step: 5)
            }
            rowDivider
            SettingRow {
                Toggle("跳过静音", isOn: Binding(get: { settings.skipSilence }, set: settings.setSkipSilence))
            }
            rowDivider
            SettingRow {
                Stepper("片头跳过  \(settings.skipIntro) 秒",
                        value: Binding(get: { settings.skipIntro }, set: settings.setSkipIntro), in: 0...300, step: 5)
            }
            rowDivider
            SettingRow {
                Stepper("片尾跳过  \(settings.skipOutro) 秒",
                        value: Binding(get: { settings.skipOutro }, set: settings.setSkipOutro), in: 0...300, step: 5)
            }
            rowDivider
            SettingRow {
                Picker("默认定时", selection: Binding(get: { settings.sleepMinutes }, set: settings.setSleep)) {
                    Text("关闭").tag(0)
                    Text("5 分钟").tag(5)
                    Text("10 分钟").tag(10)
                    Text("15 分钟").tag(15)
                    Text("30 分钟").tag(30)
                    Text("45 分钟").tag(45)
                    Text("60 分钟").tag(60)
                }
            }
            rowDivider
            SettingRow {
                Toggle("定时结束后接着播", isOn: Binding(get: { settings.sleepResume }, set: settings.setSleepResume))
            }
            rowDivider
            SettingRow {
                Toggle("定时结束前渐弱", isOn: Binding(get: { settings.sleepFade }, set: settings.setSleepFade))
            }
            rowDivider
            SettingRow {
                Toggle("导航播报时压低音量", isOn: Binding(get: { settings.duckOnNavigation }, set: settings.setDuckOnNavigation))
            }
            rowDivider
            SettingRow {
                Toggle("摇一摇重新计时", isOn: Binding(
                    get: { settings.shakeToResetTimer },
                    set: { settings.setShakeToResetTimer($0); player.refreshShakeDetection() }
                ))
            }
            SettingRow {
                Text("「渐弱」最后 30 秒把音量缓缓降到 0；预缓存与章节规则在书籍详情页/目录页进入。")
                    .font(.caption2).foregroundColor(.secondary)
            }
        }
    }

    // —— 4. 搜索（对齐 5.8.1 搜索组） ——
    private var searchContent: some View {
        VStack(spacing: 0) {
            SettingRow {
                Stepper("同时搜索  \(settings.searchConcurrency) 个源",
                        value: Binding(get: { settings.searchConcurrency }, set: settings.setConcurrency), in: 1...12)
            }
            rowDivider
            SettingRow {
                Stepper("搜索超时  \(settings.searchTimeout) 秒",
                        value: Binding(get: { settings.searchTimeout }, set: settings.setTimeout), in: 3...30, step: 1)
            }
            rowDivider
            SettingNavRow(title: "听书源插件管理", icon: "puzzlepiece.extension") { PluginsView() }
        }
    }

    // —— 5. 内置源（对齐 5.8.1 内置源组） ——
    private var builtinContent: some View {
        VStack(spacing: 0) {
            SettingNavRow(title: "我的电台", icon: "radio") { RadioView() }
            rowDivider
            SettingNavRow(title: "本地文件", icon: "folder") { LocalFilesView() }
        }
    }

    // —— 书源健康 ——
    private var healthContent: some View {
        VStack(spacing: 0) {
            let failedCount = registry.failureRecords.values.filter { $0.failures > 0 }.count
            SettingRow {
                Text("连续失败的源")
                Spacer()
                Text("\(failedCount) 个 · 已停用 \(registry.disabledSourceIDs.count) 个")
                    .font(.caption).foregroundColor(failedCount > 0 ? .orange : .secondary)
            }
            rowDivider
            SettingRow {
                Stepper("连续失败 \(registry.autoDisableThreshold) 次自动停用",
                        value: Binding(get: { registry.autoDisableThreshold },
                                       set: { registry.autoDisableThreshold = $0 }), in: 2...20)
            }
            rowDivider
            SettingRow {
                Button { registry.clearFailureRecords() } label: {
                    Label("清空失败统计", systemImage: "arrow.counterclockwise")
                }
            }
            rowDivider
            SettingRow {
                Button {
                    guard !isProbing else { return }
                    isProbing = true
                    probeResults = []
                    Task { @MainActor in
                        await registry.probeAll(onResult: { probeResults.append($0) },
                                                onFinish: { isProbing = false })
                    }
                } label: {
                    Label(isProbing ? "测活中…" : "一键测活所有源", systemImage: "waveform.path.ecg")
                }
                .disabled(isProbing)
            }
            if !probeResults.isEmpty {
                let okCount = probeResults.filter { $0.ok }.count
                rowDivider
                SettingRow {
                    Text("测活完成：\(okCount)/\(probeResults.count) 个可用")
                    Spacer()
                    Button("收起") { probeResults = [] }.font(.caption)
                }
                ForEach(probeResults.sorted { $0.ok == $1.ok ? false : $0.ok }) { r in
                    SettingRow {
                        Image(systemName: r.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundColor(r.ok ? .green : .red)
                        Text(r.name).font(.caption).lineLimit(1)
                        Spacer()
                        Text(r.ok ? "\(r.count) 本" : "无结果").font(.caption2).foregroundColor(.secondary)
                    }
                }
            }
            SettingRow {
                Text("播放/解析失败的源会被记录，达到阈值自动停用；测活会用通用关键词并发搜索每个源。")
                    .font(.caption2).foregroundColor(.secondary)
            }
        }
    }

    // —— 数据 ——
    private var dataContent: some View {
        VStack(spacing: 0) {
            SettingRow {
                Text("书架 / 书签 / 已下载缓存")
                Spacer()
                Text("\(library.items.count) 本 · \(bookmarks.items.count) 书签 · \(String(format: "%.1f", cacheSize)) MB")
                    .font(.caption).foregroundColor(.secondary)
            }
            rowDivider
            SettingRow {
                Button(role: .destructive) { showClearConfirm = true } label: {
                    Label("清理缓存", systemImage: "trash")
                }
            }
            rowDivider
            SettingRow {
                Button(role: .destructive) { bookmarks.clearAll() } label: {
                    Label("删除全部书签", systemImage: "bookmark.slash")
                }
            }
            rowDivider
            SettingRow {
                Button(role: .destructive) { showClearRecordsConfirm = true } label: {
                    Label("删除播放记录", systemImage: "clock.arrow.circlepath")
                }
            }
        }
    }

    // —— 运行日志（从插件页移入设置页） ——
    private var logsContent: some View {
        VStack(spacing: 0) {
            if registry.logs.isEmpty {
                SettingRow {
                    Text("暂无日志。到发现页点开任意书源后，日志会显示在这里。")
                        .font(.caption2).foregroundColor(.secondary)
                }
            } else {
                ForEach(Array(registry.logs.enumerated()), id: \.offset) { _, line in
                    SettingRow {
                        Text(line).font(.caption2).monospaced().textSelection(.enabled)
                    }
                    rowDivider
                }
                SettingRow {
                    HStack(spacing: 12) {
                        Button("清空日志") { registry.clearLogs() }
                        Spacer()
                        Button("复制全部日志") { UIPasteboard.general.string = registry.logs.joined(separator: "\n") }
                    }
                }
            }
        }
    }

    private var rowDivider: some View { Divider().padding(.leading, 16) }

    private func limitNote(_ text: String) -> some View {
        SettingRow {
            Text(text).font(.caption).foregroundColor(.secondary)
        }
    }
}

/// 5.8.1 风格可折叠分组卡片：圆角白底 + 标题 + 灰色摘要 + 右侧下拉箭头。
/// 【v1.1.39】每个卡片自持 @State isExpanded，不再共享 @Binding Set<String>：
/// 彻底避免底部卡片点击时改共享集合→body 重算→容器重建→手势被吞导致「最下面几个点不开」。
private struct SettingGroupCard<Content: View>: View {
    let title: String
    let subtitle: String
    @State private var isExpanded = false
    @ViewBuilder let content: () -> Content

    init(title: String, subtitle: String,
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(.headline).foregroundColor(.primary)
                        Text(subtitle).font(.caption).foregroundColor(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.caption.bold())
                        .foregroundColor(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if isExpanded {
                Divider().padding(.leading, 16)
                content().padding(.vertical, 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(12)
    }
}

/// 【v1.1.39】整行可点的跳转行：NavigationLink 自身撑满整行 + contentShape(Rectangle)，
/// 避免嵌套在 SettingRow 的 HStack/frame 中时点击区域只剩文字、看着像「点不开」。
private struct SettingNavRow<Destination: View>: View {
    let title: String
    let icon: String
    @ViewBuilder let destination: () -> Destination

    init(title: String, icon: String,
         @ViewBuilder destination: @escaping () -> Destination) {
        self.title = title
        self.icon = icon
        self.destination = destination
    }

    var body: some View {
        NavigationLink { destination() } label: {
            HStack(spacing: 10) {
                Label(title, systemImage: icon)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption).foregroundColor(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// 组内行容器：统一左右留白与行高
private struct SettingRow<Content: View>: View {
    @ViewBuilder let content: () -> Content
    init(@ViewBuilder content: @escaping () -> Content) { self.content = content }
    var body: some View {
        HStack(spacing: 10) {
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 统计三格单元（听书统计展开内容复用）
private struct SettingsStatCell: View {
    let title: String
    let value: String
    let color: Color
    var body: some View {
        VStack(spacing: 5) {
            Text(title).font(.caption).foregroundColor(.secondary)
            Text(value).font(.subheadline.bold()).foregroundColor(color).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
    }
}
