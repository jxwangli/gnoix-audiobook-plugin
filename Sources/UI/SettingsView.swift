import SwiftUI
import GnoixPluginKit

/// 【v1.4.0 / v1.5.0】设置页：对齐 5.8.1 SettingsScreen 的分组结构。
/// v1.5.0 新增二级入口：下载管理 / 本地文件 / 收听统计 / 我的电台 / 外观 / 账号 / 关于。
struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettingsStore
    @EnvironmentObject private var registry: SourceRegistry
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var bookmarks: BookmarksStore
    @EnvironmentObject private var player: AudioPlayerManager   // 【v1.1.28】摇一摇开关联动传感器启停
    @State private var showClearConfirm = false
    @State private var showClearRecordsConfirm = false
    @State private var cacheSize: Double = 0
    // 【v1.1.9】书源主动测活状态
    @State private var isProbing = false
    @State private var probeResults: [SourceRegistry.ProbeResult] = []

    var body: some View {
        NavigationStack {
            List {
                // —— 功能入口（v1.5.0） ——
                Section("功能") {
                    NavigationLink { BookmarksView() } label: {
                        Label("书签", systemImage: "bookmark")
                    }
                    NavigationLink { DownloadsView() } label: {
                        Label("下载管理", systemImage: "square.and.arrow.down")
                    }
                    NavigationLink { LocalFilesView() } label: {
                        Label("本地文件", systemImage: "folder")
                    }
                    NavigationLink { RadioView() } label: {
                        Label("我的电台", systemImage: "radio")
                    }
                    NavigationLink { StatsView() } label: {
                        Label("收听统计", systemImage: "chart.bar")
                    }
                    NavigationLink { AccountsView() } label: {
                        Label("账号与登录", systemImage: "person.crop.circle")
                    }
                    NavigationLink { AppearanceView() } label: {
                        Label("外观主题", systemImage: "paintbrush")
                    }
                }

                // —— 播放 ——
                Section("播放") {
                    Stepper("默认倍速  \(String(format: "%.1f", settings.defaultSpeed))x",
                            value: Binding(
                                get: { Int(settings.defaultSpeed * 10) },
                                set: { settings.setSpeed(Float($0) / 10.0) }
                            ), in: 5...30)
                    Toggle("自动播放下一集", isOn: Binding(get: { settings.autoPlayNext }, set: settings.setAutoNext))
                    Toggle("打开应用后自动播放", isOn: Binding(get: { settings.autoPlayOnLaunch }, set: settings.setAutoLaunch))
                    Stepper("续播往回退  \(settings.resumeRewind) 秒", value: Binding(get: { settings.resumeRewind }, set: settings.setRewind), in: 0...60, step: 5)
                    Stepper("快进步长  \(settings.seekStep) 秒", value: Binding(get: { settings.seekStep }, set: settings.setSeekStep), in: 5...60, step: 5)
                    Toggle("跳过静音", isOn: Binding(get: { settings.skipSilence }, set: settings.setSkipSilence))
                }

                // —— 片头片尾 ——
                Section("跳过片头片尾（对所有书生效）") {
                    Stepper("片头跳过  \(settings.skipIntro) 秒", value: Binding(get: { settings.skipIntro }, set: settings.setSkipIntro), in: 0...300, step: 5)
                    Stepper("片尾跳过  \(settings.skipOutro) 秒", value: Binding(get: { settings.skipOutro }, set: settings.setSkipOutro), in: 0...300, step: 5)
                    Text("设为 0 表示不跳过。单本可在书籍详情页单独覆盖。")
                        .font(.caption2).foregroundColor(.secondary)
                }

                // —— 定时 ——
                Section("定时关闭") {
                    Picker("默认定时", selection: Binding(get: { settings.sleepMinutes }, set: settings.setSleep)) {
                        Text("关闭").tag(0)
                        Text("5 分钟").tag(5)
                        Text("10 分钟").tag(10)
                        Text("15 分钟").tag(15)
                        Text("30 分钟").tag(30)
                        Text("45 分钟").tag(45)
                        Text("60 分钟").tag(60)
                    }
                    Toggle("定时结束后接着播", isOn: Binding(get: { settings.sleepResume }, set: settings.setSleepResume))
                    // 【v1.1.28】官方：定时结束前渐弱
                    Toggle("定时结束前渐弱", isOn: Binding(get: { settings.sleepFade }, set: settings.setSleepFade))
                    // 【v1.1.28】官方：导航播报时压低音量 / 摇一摇重新计时
                    Toggle("导航播报时压低音量", isOn: Binding(get: { settings.duckOnNavigation }, set: settings.setDuckOnNavigation))
                    Toggle("摇一摇重新计时", isOn: Binding(
                        get: { settings.shakeToResetTimer },
                        set: { settings.setShakeToResetTimer($0); player.refreshShakeDetection() }
                    ))
                    Text("开始播放时自动开始计时，到点暂停。「接着播」到点暂停后续播并重新计时；「渐弱」最后 10 秒把音量缓缓降到 0；「摇一摇」睡前摇一下手机即可重新计时。")
                        .font(.caption2).foregroundColor(.secondary)
                }

                // —— 搜索 ——
                Section("搜索") {
                    Stepper("同时搜索  \(settings.searchConcurrency) 个源", value: Binding(get: { settings.searchConcurrency }, set: settings.setConcurrency), in: 1...12)
                    Stepper("搜索超时  \(settings.searchTimeout) 秒", value: Binding(get: { settings.searchTimeout }, set: settings.setTimeout), in: 3...30, step: 1)
                    NavigationLink { PluginsView() } label: {
                        Label("听书源插件管理", systemImage: "puzzlepiece.extension")
                    }
                }

                // —— 【v1.1.7】书源健康 ——
                Section("书源健康") {
                    let failedCount = registry.failureRecords.values.filter { $0.failures > 0 }.count
                    HStack {
                        Text("连续失败的源")
                        Spacer()
                        Text("\(failedCount) 个 · 已停用 \(registry.disabledSourceIDs.count) 个")
                            .font(.caption).foregroundColor(failedCount > 0 ? .orange : .secondary)
                    }
                    Stepper("连续失败 \(registry.autoDisableThreshold) 次自动停用",
                            value: Binding(get: { registry.autoDisableThreshold },
                                           set: { registry.autoDisableThreshold = $0 }), in: 2...20)
                    Button { registry.clearFailureRecords() } label: {
                        Label("清空失败统计", systemImage: "arrow.counterclockwise")
                    }
                    // 【v1.1.9】主动批量测活：并发搜索所有启用源，实时显示每个源可用状态
                    Button {
                        guard !isProbing else { return }
                        isProbing = true
                        probeResults = []
                        Task { @MainActor in
                            await registry.probeAll(onResult: { result in
                                probeResults.append(result)
                            }, onFinish: {
                                isProbing = false
                            })
                        }
                    } label: {
                        Label(isProbing ? "测活中…" : "一键测活所有源", systemImage: "waveform.path.ecg")
                    }
                    .disabled(isProbing)
                    if !probeResults.isEmpty {
                        let okCount = probeResults.filter { $0.ok }.count
                        HStack {
                            Text("测活完成：\(okCount)/\(probeResults.count) 个可用")
                            Spacer()
                            Button("收起") { probeResults = [] }.font(.caption)
                        }
                        ForEach(probeResults.sorted { (a, b) in a.ok == b.ok ? false : a.ok }) { r in
                            HStack {
                                Image(systemName: r.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .foregroundColor(r.ok ? .green : .red)
                                Text(r.name).font(.caption).lineLimit(1)
                                Spacer()
                                Text(r.ok ? "\(r.count) 本" : "无结果")
                                    .font(.caption2).foregroundColor(.secondary)
                            }
                        }
                    }
                    Text("播放/解析失败的源会被记录，达到阈值自动停用；重新可用后手动启用即清零。测活会用通用关键词并发搜索每个源。")
                        .font(.caption2).foregroundColor(.secondary)
                }

                // —— 数据 ——
                Section("数据") {
                    HStack {
                        Text("书架 / 书签 / 已下载缓存")
                        Spacer()
                        Text("\(library.items.count) 本 · \(bookmarks.items.count) 书签 · \(String(format: "%.1f", cacheSize)) MB")
                            .font(.caption).foregroundColor(.secondary)
                    }
                    Button(role: .destructive) { showClearConfirm = true } label: {
                        Label("清理缓存", systemImage: "trash")
                    }
                    Button(role: .destructive) { bookmarks.clearAll() } label: {
                        Label("删除全部书签", systemImage: "bookmark.slash")
                    }
                    // 【v1.7.0】缓存上限（对齐 5.8.1 可设缓存上限）
                    Picker("缓存上限", selection: Binding(get: { settings.cacheLimitMB }, set: settings.setCacheLimit)) {
                        Text("不限").tag(0)
                        Text("100 MB").tag(100)
                        Text("500 MB").tag(500)
                        Text("1 GB").tag(1000)
                        Text("2 GB").tag(2000)
                    }
                    // 【v1.7.0】删除播放记录（官方：删除播放记录）
                    Button(role: .destructive) { showClearRecordsConfirm = true } label: {
                        Label("删除播放记录", systemImage: "clock.arrow.circlepath")
                    }
                }

                // —— 关于 ——
                Section("关于") {
                    NavigationLink { AboutView() } label: {
                        Label("关于与更新说明", systemImage: "info.circle")
                    }
                    HStack {
                        Text("版本")
                        Spacer()
                        Text("1.1.34").fontWeight(.semibold).foregroundColor(.orange)
                    }
                }
            }
            .navigationTitle("设置")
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
}
