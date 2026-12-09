import SwiftUI
import GnoixPluginKit

/// 听书模块根视图：对齐 ssts 5.8.1 的 AppRootV 结构
/// 【v1.5.0】5 个主 Tab（书架/发现/搜索/书签/设置），对齐 5.8.1 的 TabBar；
/// 下载/本地/统计/电台/外观/关于 作为二级入口放在「设置」页，避免 TabBar 拥挤。
/// MiniPlayer 悬浮条 + 全屏播放页覆盖全局。
@MainActor
public struct AudioBookRootView: View {
    @EnvironmentObject private var registry: SourceRegistry
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var bookmarks: BookmarksStore
    @EnvironmentObject private var settings: AppSettingsStore
    @EnvironmentObject private var bookPrefs: BookPrefsStore
    @EnvironmentObject private var listenStats: ListenStatsStore
    @EnvironmentObject private var radios: RadioStore
    @EnvironmentObject private var localFiles: LocalFilesStore
    private let context: GnoixModuleContext
    @State private var selection = 0
    @State private var didAutoLaunch = false   // 【v1.8.0】「打开应用自动播放」只触发一次

    public init(context: GnoixModuleContext) { self.context = context }

    /// 主题色：用户自定义优先，否则跟随宿主
    private var accent: Color {
        if !settings.accentHex.isEmpty, let c = Color(hex: settings.accentHex) { return c }
        return context.theme.accentColor
    }

    private var scheme: ColorScheme? {
        switch settings.colorScheme {
        case 1: return .light
        case 2: return .dark
        default: return nil
        }
    }

    public var body: some View {
        // 【v1.2.0】修复迷你条挡页签：
        // 旧版用 .safeAreaInset(edge:.bottom) 加在 TabView 外部，SwiftUI 把 inset 视图
        // 叠在 TabView 的 TabBar 之上，真机上表现为迷你条压住插件的 5 个页签。
        // 改为 VStack：TabView 与迷你条各占独立一行，迷你条在页签「上方」，绝不遮挡。
        VStack(spacing: 0) {
            TabView(selection: $selection) {
                LibraryView().tabItem { Label("书架", systemImage: "books.vertical") }.tag(0)
                DiscoverView().tabItem { Label("发现", systemImage: "square.grid.2x2") }.tag(1)
                SearchView().tabItem { Label("搜索", systemImage: "magnifyingglass") }.tag(2)
                PluginsView().tabItem { Label("插件", systemImage: "puzzlepiece.extension") }.tag(3)
                SettingsView().tabItem { Label("设置", systemImage: "gearshape") }.tag(4)
            }
            // 【v1.1.16】对齐 5.8.1：有播放记录（真正播放 or 待续播迷你条）且全屏未展开时，
            // 在页签上方显示迷你条（独立行，不覆盖）。冷启动常驻，点播放才真正续播。
            if player.hasMiniTrack && !player.isPlayerExpanded {
                MiniPlayerView()
                    .transition(.move(edge: .bottom))
            }
        }
        .tint(accent)
        .preferredColorScheme(scheme)
        // 【v1.1.16】对齐 5.8.1：隐藏宿主全局 TabBar（音乐/小说/听书/红果/设置），
        // 第一界面只保留插件自己的一行 TabBar（书架/发现/搜索/插件/设置）；
        // 顶部「◀ 随身听书」返回按钮仍可回宿主切换其它模块。
        .toolbar(.hidden, for: .tabBar)
        .fullScreenCover(isPresented: $player.isPlayerExpanded) {
            PlayerView()
                .environmentObject(registry)
                .environmentObject(library)
                .environmentObject(player)
                .environmentObject(bookmarks)
                .environmentObject(settings)
                .environmentObject(bookPrefs)
                .environmentObject(listenStats)
                .environmentObject(radios)
                .environmentObject(localFiles)
        }
        .onAppear {
            registry.configureIfNeeded(dataDirectory: context.storage.dataDirectory,
                                       cacheDirectory: context.storage.cacheDirectory,
                                       preferences: context.preferences, logger: context.logger)
            library.configure(dataDirectory: context.storage.dataDirectory)
            player.configure(dataDirectory: context.storage.dataDirectory)
            bookmarks.configure(dataDirectory: context.storage.dataDirectory)
            settings.configure(preferences: context.preferences, storage: context.storage)
            bookPrefs.configure(dataDirectory: context.storage.dataDirectory)
            listenStats.configure(dataDirectory: context.storage.dataDirectory)
            radios.configure(dataDirectory: context.storage.dataDirectory)
            localFiles.configure(dataDirectory: context.storage.dataDirectory)
            DownloadStore.shared.configure(dataDirectory: context.storage.dataDirectory)
            CoverLoader.shared.configure(dataDirectory: context.storage.dataDirectory)
            // 【v1.7.0】注入缓存上限（MB→字节）
            AudioFileCache.limitBytes = settings.cacheLimitMB > 0 ? Int64(settings.cacheLimitMB) * 1024 * 1024 : 0
            // 【v1.1.16】对齐 5.8.1：有播放记录即准备「待续播」迷你条，第一界面底部常驻显示。
            // 未开「打开应用自动播放」时只显示暂停态迷你条，点播放才真正续播；
            // 开了自动播放则由 autoResumeLastPlayback 覆盖为真正播放态。
            if !didAutoLaunch {
                didAutoLaunch = true
                player.prepareMiniPlayerFromRecent()
                autoResumeLastPlayback()
            }
        }
        // 【v1.6.0】发现页搜索图标 → 切到搜索 Tab
        .onReceive(NotificationCenter.default.publisher(for: .audiobookOpenSearch)) { _ in
            selection = 2
        }
        // 【v1.4.0】详情页「搜索其它源」→ 切搜索 Tab；「书签」→ 切书架 Tab（二级由 LibraryView 处理）
        .onReceive(NotificationCenter.default.publisher(for: .audiobookOpenSearchWithKeyword)) { _ in
            selection = 2
        }
        .onReceive(NotificationCenter.default.publisher(for: .audiobookOpenBookmarks)) { _ in
            selection = 0
        }
        // 【v1.1.28】修复断链：宿主 openHistory() → 切书架 Tab，落点由 LibraryView 处理（最近播放）
        .onReceive(NotificationCenter.default.publisher(for: .audiobookOpenHistory)) { _ in
            selection = 0
        }
        // 【v1.1.11】半屏目录「详情页」：收起播放页并切到书架，由 LibraryView 打开对应详情
        .onReceive(NotificationCenter.default.publisher(for: .audiobookOpenBookDetail)) { _ in
            player.isPlayerExpanded = false
            selection = 0
        }
    }

    /// 【v1.8.0】打开应用后自动播放：满足开关且当前没有在播放时，从最近播放的书断点续播。
    private func autoResumeLastPlayback() {
        guard settings.autoPlayOnLaunch, player.currentURL.isEmpty,
              let item = library.recentlyPlayed.first,
              !item.lastPlayedEpisodeURL.isEmpty,
              let source = registry.source(byID: item.sourceID) else { return }
        let epURL = item.lastPlayedEpisodeURL
        let ep = item.episodes.first { $0.url == epURL }
        let resume = library.progress(for: item.id, episodeURL: epURL)
        let pref = bookPrefs.pref(for: item.id)
        let cover = pref.coverOverride.isEmpty ? item.book.coverUrl : pref.coverOverride
        Task { @MainActor in
            let info = await Task.detached { source.engine.audioInfo(source, episodeUrl: epURL) }.value
            player.play(url: info.url, title: ep?.title ?? item.book.title, headers: info.headers,
                        itemID: item.id, episodeURL: epURL, resumeAt: resume, coverURL: cover)
            if pref.speed > 0 { player.setRate(pref.speed) }
        }
    }
}

/// 主题色 hex 解析（支持 #RRGGBB）
extension Color {
    init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = Int(s, radix: 16) else { return nil }
        self.init(red: Double((v >> 16) & 0xFF) / 255,
                  green: Double((v >> 8) & 0xFF) / 255,
                  blue: Double(v & 0xFF) / 255)
    }
}

/// 模块自有弹层挂载点：登录 / 人机验证 WebView
@MainActor
struct AudioBookOverlayPresenter: View {
    @State private var showLogin = false
    @State private var loginURL: String = ""

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .sheet(isPresented: $showLogin) {
                if let url = URL(string: loginURL) {
                    NavigationStack {
                        WebView(url: url).navigationTitle("登录 / 验证").toolbar {
                            ToolbarItem(placement: .confirmationAction) { Button("完成") { showLogin = false } }
                        }
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .audiobookOpenLogin)) { note in
                if let url = note.object as? String { loginURL = url; showLogin = true }
            }
    }
}

extension Notification.Name {
    static let audiobookOpenLogin = Notification.Name("audiobook.openLogin")
}
