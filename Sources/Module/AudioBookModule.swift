import SwiftUI
import GnoixPluginKit

/// 听书模块：对齐 ssts 的四页结构（书架 / 发现 / 播放 / 插件）。
@MainActor
public final class AudioBookModule: GnoixModule {
    public static let moduleID = "audiobook"

    public static var descriptor: GnoixModuleDescriptor {
        GnoixModuleDescriptor(
            id: moduleID,
            title: "听书",
            iconSystemName: "headphones",
            order: 45,
            version: "1.1.28"
        )
    }

    /// 声明所需能力：后台音频 + 较大缓存（对齐 ssts 的后台播放与预缓存）
    public static var capabilities: Set<GnoixCapability> { [.backgroundAudio, .largeCache] }

    private var context: GnoixModuleContext?
    public init() {}

    public func makeRootView(context: GnoixModuleContext) -> AnyView {
        self.context = context
        // 关键：在构建视图树时（而非 RootView.onAppear）就完成注册表配置。
        // SwiftUI 中子视图的 onAppear 先于父视图触发——发现页的 CategoryBrowserView
        // 会在 RootView.onAppear 之前读取 registry.allSources，若此时尚未配置，
        // 就会拿到空数组并显示"该源没有分类"，且之后不再刷新，表现为"发现页没数据"。
        SourceRegistry.shared.configureIfNeeded(dataDirectory: context.storage.dataDirectory,
                                                cacheDirectory: context.storage.cacheDirectory,
                                                preferences: context.preferences, logger: context.logger)
        LibraryStore.shared.configure(dataDirectory: context.storage.dataDirectory)
        AudioPlayerManager.shared.configure(dataDirectory: context.storage.dataDirectory)
        BookmarksStore.shared.configure(dataDirectory: context.storage.dataDirectory)
        AppSettingsStore.shared.configure(preferences: context.preferences, storage: context.storage)
        // 【v1.5.0】新功能存储：单书设置 / 收听统计 / 电台 / 本地文件
        BookPrefsStore.shared.configure(dataDirectory: context.storage.dataDirectory)
        ListenStatsStore.shared.configure(dataDirectory: context.storage.dataDirectory)
        RadioStore.shared.configure(dataDirectory: context.storage.dataDirectory)
        LocalFilesStore.shared.configure(dataDirectory: context.storage.dataDirectory)
        DownloadStore.shared.configure(dataDirectory: context.storage.dataDirectory)
        CoverLoader.shared.configure(dataDirectory: context.storage.dataDirectory)
        // 【v1.1.28】章节规则存储（对齐 5.8.1 ChapterRuleSheet）
        ChapterRuleStore.shared.configure(dataDirectory: context.storage.dataDirectory)

        // 【v1.8.0】注入「下一集」解析器：从书架当前书的 episodes 找到下一集，解析音频地址并播放。
        // 这样 MiniPlayer 的下一集按钮、播完自动续播、播放页下一集按钮三处共用同一逻辑，
        // 不再依赖某个详情页是否打开。
        let player = AudioPlayerManager.shared
        player.adjacentProvider = { itemID, episodeURL, delta in
            guard let itemID, let episodeURL,
                  let item = LibraryStore.shared.items.first(where: { $0.id == itemID }),
                  let idx = item.episodes.firstIndex(where: { $0.url == episodeURL }) else { return nil }
            let target = idx + delta
            guard item.episodes.indices.contains(target) else { return nil }
            let next = item.episodes[target]
            guard let source = SourceRegistry.shared.source(byID: item.sourceID) else { return nil }
            // 【v1.1.7】优先命中预热缓存（下一集切集秒开），未命中才现场解析
            let info: SstsJSEngine.SstsAudioInfo
            if delta > 0, let warmed = SourceSwitchService.shared.takePrewarmed(itemID: itemID, episodeURL: next.url) {
                info = warmed
            } else {
                info = await Task.detached { source.engine.audioInfo(source, episodeUrl: next.url) }.value
            }
            // 解析成功清零当前源失败统计
            if !info.url.isEmpty { SourceRegistry.shared.recordSuccess(sourceID: item.sourceID) }
            let pref = BookPrefsStore.shared.pref(for: itemID)
            let cover = pref.coverOverride.isEmpty ? item.book.coverUrl : pref.coverOverride
            let resume = LibraryStore.shared.progress(for: itemID, episodeURL: next.url)
            return AutoNextEpisode(url: info.url, title: next.title, headers: info.headers,
                                   itemID: itemID, episodeURL: next.url, coverURL: cover,
                                   resumeAt: resume, speed: pref.speed, sourceID: item.sourceID)
        }

        // 【v1.1.7】播放失败自动换源 + 下一集预热
        player.failoverProvider = { itemID, episodeURL, title in
            let sid = itemID?.components(separatedBy: "||").first
            if let sid, !sid.isEmpty { SourceRegistry.shared.recordFailure(sourceID: sid, reason: "播放失败: \(title)") }
            return await SourceSwitchService.shared.switchSource(
                itemID: itemID, episodeURL: episodeURL, title: title, excludeSourceID: sid)
        }
        player.prewarmProvider = { itemID, episodeURL in
            await SourceSwitchService.shared.prewarmNext(itemID: itemID, episodeURL: episodeURL)
        }
        player.episodeContextProvider = { itemID, episodeURL in
            guard let itemID, let episodeURL,
                  let item = LibraryStore.shared.items.first(where: { $0.id == itemID }),
                  let idx = item.episodes.firstIndex(where: { $0.url == episodeURL }) else {
                return (0, 0, false)
            }
            return (idx + 1, item.episodes.count, idx + 1 < item.episodes.count)
        }

        // 【v1.4.0】封面兜底：书架无封面时按书名搜索真实封面（对齐官方 CoverScraper）。
        // guoguo/念音系书源只在 search/categoryPage 的 img.absUrl('src') 返回封面，
        // bookDetail 与「打开应用自动播放」续播链路封面为空，播放页会显示首字占位。
        player.coverFallbackProvider = { itemID in
            guard let itemID,
                  let item = LibraryStore.shared.items.first(where: { $0.id == itemID }),
                  let source = SourceRegistry.shared.source(byID: item.sourceID) else { return "" }
            let title = item.book.title
            guard !title.isEmpty else { return "" }
            return await Task.detached {
                let res = source.engine.search(source, keywords: title, page: 1)
                if let exact = res.books.first(where: { $0.bookUrl == item.book.bookUrl && !$0.coverUrl.isEmpty }) {
                    return exact.coverUrl
                }
                return res.books.first(where: { !$0.coverUrl.isEmpty })?.coverUrl ?? ""
            }.value
        }

        // 注入本地音频缓存日志：宿主日志 + 插件调试页日志双通道，便于真机验证下载链路
        AudioFileCache.onLog = { line in
            context.logger.log(line, level: .info, tag: "音频缓存")
            SourceRegistry.shared.appendLog(line)
        }
        return AnyView(AudioBookRootView(context: context))
    }

    public func makeSettingsView(context: GnoixModuleContext) -> AnyView? {
        AnyView(AudioBookSettingsView())
    }

    public func moduleDidActivate() {
        context?.logger.log("听书模块已激活", level: .info, tag: "听书")
        GnoixRouterAccess.router?.contentDidLoad(moduleID: Self.moduleID)
    }

    public func moduleDidDeactivate() {
        // 播放器继续后台播放，不暂停（对齐 ssts 后台播放语义）
    }

    public func moduleWillUnload() {
        AudioPlayerManager.shared.saveProgress()
    }
}

/// 模块提供的环境对象：注册表 + 书架 + 播放器
@MainActor
final class AudioBookEnvironmentProvider: NSObject, GnoixModuleEnvironmentProviding {
    static let shared = AudioBookEnvironmentProvider()

    func environmentObjects() -> [(id: String, object: any ObservableObject)] {
        [
            ("audiobook.registry", SourceRegistry.shared),
            ("audiobook.library", LibraryStore.shared),
            ("audiobook.player", AudioPlayerManager.shared),
            ("audiobook.bookmarks", BookmarksStore.shared),
            ("audiobook.settings", AppSettingsStore.shared),
            ("audiobook.bookPrefs", BookPrefsStore.shared),
            ("audiobook.listenStats", ListenStatsStore.shared),
            ("audiobook.radios", RadioStore.shared),
            ("audiobook.localFiles", LocalFilesStore.shared),
            ("audiobook.downloads", DownloadStore.shared)
        ]
    }
}

/// 模块自有弹层：登录页 / 人机验证页（Web 视图），由宿主统一挂载。
@MainActor
final class AudioBookSurfaceProvider: NSObject, GnoixModuleSurfaceProviding {
    static let shared = AudioBookSurfaceProvider()

    func makeOverlayPresenter() -> AnyView { AnyView(AudioBookOverlayPresenter()) }
    func openSearch() { NotificationCenter.default.post(name: .audiobookOpenSearch, object: nil) }
    func openHistory() { NotificationCenter.default.post(name: .audiobookOpenHistory, object: nil) }
}

extension Notification.Name {
    static let audiobookOpenSearch = Notification.Name("audiobook.openSearch")
    static let audiobookOpenHistory = Notification.Name("audiobook.openHistory")
    // 【v1.4.0】详情页「搜索其它源」携带预填关键词；「书签」跳到书签 Tab
    static let audiobookOpenSearchWithKeyword = Notification.Name("audiobook.openSearchWithKeyword")
    static let audiobookOpenBookmarks = Notification.Name("audiobook.openBookmarks")
    // 【v1.1.11】半屏目录「详情页」：携带 LibraryItem.id，跳到书架对应书籍详情
    static let audiobookOpenBookDetail = Notification.Name("audiobook.openBookDetail")
}
