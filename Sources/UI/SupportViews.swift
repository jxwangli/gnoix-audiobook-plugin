import SwiftUI
import WebKit

/// 轻量 WebView：用于源登录 / 人机验证（render/sniff/loginUrl 场景在插件里的落点）
struct WebView: UIViewRepresentable {
    let url: URL
    func makeUIView(context: Context) -> WKWebView {
        let web = WKWebView()
        web.load(URLRequest(url: url))
        return web
    }
    func updateUIView(_ web: WKWebView, context: Context) {}
}

/// 书架条目详情：显示封面/进度，点击目录可继续播放（对齐 5.8.1 BookDetailScreen）
struct BookDetailView: View {
    let item: LibraryItem
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var registry: SourceRegistry
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var bookPrefs: BookPrefsStore
    @EnvironmentObject private var settings: AppSettingsStore
    @State private var reversed = false
    @State private var showBookSettings = false
    @State private var chapterFilter = ""   // 官方：筛选章节标题
    @State private var detailCoverUrl = ""
    @State private var detailArtist = ""    // 【v1.2.0】官方：演播
    @State private var showSearch = false
    @State private var downloaded: Set<String> = []
    @State private var initialEpisodes = 120 // 分批显示，滚动到底再扩容
    // 【v1.4.0】官方「更多菜单」
    @State private var showRangeDownload = false
    @State private var rangeFrom = ""
    @State private var rangeTo = ""
    @State private var batchStatus = ""

    private var sourceName: String { registry.source(byID: item.sourceID)?.name ?? item.sourceID }
    private var effectiveCover: String { detailCoverUrl.isEmpty ? item.book.coverUrl : detailCoverUrl }

    /// 【v1.1.0】预览取前 N 集：List 虽懒加载，但 3977 行的 enumerated 数组与正文构建仍拖慢首屏。
    /// 用 lazy + prefix 避免整表复制/过滤，滚动到底再扩容。
    private var orderedEpisodes: [SstsEpisode] {
        let keyword = chapterFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        let match: (SstsEpisode) -> Bool = { ep in
            keyword.isEmpty || ep.title.localizedCaseInsensitiveContains(keyword)
        }
        if reversed {
            return Array(item.episodes.reversed().lazy.filter(match).prefix(initialEpisodes))
        }
        return Array(item.episodes.lazy.filter(match).prefix(initialEpisodes))
    }

    private var totalEpisodes: Int {
        let keyword = chapterFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        return keyword.isEmpty ? item.episodes.count
            : item.episodes.filter { $0.title.localizedCaseInsensitiveContains(keyword) }.count
    }

    /// 【v1.1.10】定位到当前/上次播放集：先扩容分批列表让其出现在渲染范围，再滚动过去。
    private func scrollToCurrentEpisode(_ proxy: ScrollViewProxy) {
        let target = player.currentEpisodeURL ?? item.lastPlayedEpisodeURL
        guard !target.isEmpty else { return }
        guard let idx = item.episodes.firstIndex(where: { $0.url == target }) else { return }
        // 分批显示默认只有前 120 集；当前集靠后时先扩容，否则 scrollTo 找不到目标行。
        if idx >= initialEpisodes {
            initialEpisodes = min(idx + 30, item.episodes.count)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            withAnimation(nil) { proxy.scrollTo(target, anchor: .top) }
        }
    }

    var body: some View {
        // 【v1.1.23】按用户要求把"没在播"进的这一页本身改成 5.8.1 整页样式：
        // 完整复用已验证的整页目录（顶部封面/书名/作者/演播/状态/来源胶囊/简介/继续播放/
        // 上次听到第N集 + 共N集准星搜索倒序 + 分段标签 + 无序号目录 + 底部迷你条）。
        // 分流路由保持不变（见 LibraryView 的 BookDetailRouter），仅替换本页 UI。
        FullChapterListView(focusItem: item, embedded: true)
    }

    private func fmtClock(_ t: TimeInterval) -> String {
        guard t.isFinite && t >= 0 else { return "0分0秒" }
        return "\(Int(t) / 60)分\(Int(t) % 60)秒"
    }

    /// 刷新章节：重新解析目录并覆盖（不丢进度）
    private func refreshChapters() async {
        guard let source = registry.source(byID: item.sourceID) else { return }
        let detail = await Task.detached {
            source.engine.bookDetail(source, bookUrl: item.book.bookUrl, loadEpisodes: true)
        }.value
        await MainActor.run {
            if !detail.episodes.isEmpty {
                library.addOrUpdate(sourceID: item.sourceID, book: item.book, episodes: detail.episodes)
            }
        }
    }

    private func searchOtherSources() {
        NotificationCenter.default.post(name: .audiobookOpenSearchWithKeyword, object: item.book.title)
    }

    private func downloadAll() async {
        guard let source = registry.source(byID: item.sourceID), !item.episodes.isEmpty else { return }
        await MainActor.run { batchStatus = "下载 0/\(item.episodes.count)" }
        for (i, ep) in item.episodes.enumerated() {
            let info = await Task.detached { source.engine.audioInfo(source, episodeUrl: ep.url) }.value
            if !info.url.isEmpty {
                let local = await AudioFileCache.shared.ensureLocalFile(url: info.url, headers: info.headers, ext: ".mp3")
                if let local {
                    await MainActor.run {
                        DownloadStore.shared.add(episodeURL: ep.url, title: ep.title,
                                                 bookTitle: item.book.title, sourceID: item.sourceID, localFile: local)
                    }
                }
            }
            let n = i + 1
            if n % 5 == 0 || n == item.episodes.count {
                await MainActor.run { batchStatus = "下载 \(n)/\(item.episodes.count)" }
            }
        }
        await MainActor.run { downloaded = Set(item.episodes.map { $0.url }) }
    }

    private func downloadRange(from: Int, to: Int) async {
        guard let source = registry.source(byID: item.sourceID), from <= to else { return }
        let targets = Array(item.episodes[from...to])
        await MainActor.run { batchStatus = "下载 0/\(targets.count)" }
        for (i, ep) in targets.enumerated() {
            if DownloadStore.shared.isPaused { break }   // 【v1.1.26】暂停全部
            let info = await Task.detached { source.engine.audioInfo(source, episodeUrl: ep.url) }.value
            if !info.url.isEmpty {
                let local = await AudioFileCache.shared.ensureLocalFile(url: info.url, headers: info.headers, ext: ".mp3")
                if let local {
                    await MainActor.run {
                        DownloadStore.shared.add(episodeURL: ep.url, title: ep.title,
                                                 bookTitle: item.book.title, sourceID: item.sourceID, localFile: local)
                    }
                }
            }
            let n = i + 1
            if n % 5 == 0 || n == targets.count {
                await MainActor.run { batchStatus = "下载 \(n)/\(targets.count)" }
            }
        }
        await MainActor.run { for ep in targets { downloaded.insert(ep.url) } }
    }

    private func bookInfoRow(_ label: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.caption2).foregroundColor(.secondary)
            Text(value.isEmpty ? "—" : value).font(.caption2).lineLimit(1)
        }
    }

    /// 【v1.2.0】进入详情页后台拉真实封面/演播：guoguo 系 bookDetail 不返回封面，
    /// 此时用书名单源搜索兜底（search 的 img.absUrl('src') 才有真实封面）。拿到回写书架。
    private func loadRealCover() async {
        guard let source = registry.source(byID: item.sourceID) else { return }
        let bookURL = item.book.bookUrl
        let itemID = item.id
        let title = item.book.title
        let cover = item.book.coverUrl
        let detail = await Task.detached {
            source.engine.bookDetail(source, bookUrl: bookURL, loadEpisodes: false)
        }.value
        var foundCover = detail.coverUrl
        let artist = detail.artist.isEmpty ? "" : detail.artist
        if foundCover.isEmpty && cover.isEmpty {
            foundCover = await Task.detached {
                let res = source.engine.search(source, keywords: title, page: 1)
                if let exact = res.books.first(where: { $0.bookUrl == bookURL }), !exact.coverUrl.isEmpty { return exact.coverUrl }
                return res.books.first(where: { !$0.coverUrl.isEmpty })?.coverUrl ?? ""
            }.value
        }
        let finalCover = foundCover
        await MainActor.run {
            if !artist.isEmpty { detailArtist = artist }
            if !finalCover.isEmpty {
                detailCoverUrl = finalCover
                library.updateCover(itemID: itemID, coverURL: finalCover)
            }
        }
    }

    /// 【v1.2.0】单集下载
    private func downloadEpisode(_ ep: SstsEpisode) async {
        guard let source = registry.source(byID: item.sourceID) else { return }
        let info = await Task.detached { source.engine.audioInfo(source, episodeUrl: ep.url) }.value
        guard !info.url.isEmpty else { return }
        let local = await AudioFileCache.shared.ensureLocalFile(url: info.url, headers: info.headers, ext: ".mp3")
        if let local {
            await MainActor.run {
                DownloadStore.shared.add(episodeURL: ep.url, title: ep.title,
                                         bookTitle: item.book.title, sourceID: item.sourceID, localFile: local)
                downloaded.insert(ep.url)
            }
        }
    }

    private func playEpisode(_ ep: SstsEpisode) async {
        guard let source = registry.source(byID: item.sourceID) else { return }
        if player.currentEpisodeURL == ep.url && player.isPlaying { player.pause(); return }
        let info = await Task.detached { source.engine.audioInfo(source, episodeUrl: ep.url) }.value
        let itemID = item.id
        let resume = library.progress(for: itemID, episodeURL: ep.url)
        let p = bookPrefs.pref(for: itemID)
        let cover = p.coverOverride.isEmpty ? item.book.coverUrl : p.coverOverride
        await MainActor.run {
            player.play(url: info.url, title: ep.title, headers: info.headers,
                        itemID: itemID, episodeURL: ep.url, resumeAt: resume,
                        coverURL: cover)
            if p.speed > 0 { player.setRate(p.speed) }
        }
    }
}

/// 宿主设置页入口：复用完整的 SettingsView（v1.4.0）
struct AudioBookSettingsView: View {
    var body: some View {
        SettingsView()
    }
}

// MARK: - 【v1.1.7】一键换源面板
/// 列出其他书源的同名书，点选后切到该源对应章节继续播放。
struct SourceSwitchSheet: View {
    let currentItemID: String?
    let currentEpisodeURL: String?
    let currentSourceID: String
    let onPick: (AutoNextEpisode?) -> Void
    @EnvironmentObject private var registry: SourceRegistry
    @State private var candidates: [SourceSwitchService.Candidate] = []
    @State private var loading = true
    @State private var pickingID: String? = nil

    var body: some View {
        NavigationStack {
            Group {
                if loading {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在搜索其它书源…").font(.caption).foregroundColor(.secondary)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if candidates.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "arrow.triangle.swap").font(.system(size: 40)).foregroundColor(.secondary)
                        Text("没有找到其它可读书源").foregroundColor(.secondary)
                        Text("该书可能只在当前书源提供").font(.caption).foregroundColor(.secondary)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        Section {
                            Text("点选后切换到该源的同名章节继续播放").font(.caption).foregroundColor(.secondary)
                        }
                        ForEach(candidates) { c in
                            Button {
                                Task {
                                    guard let iid = currentItemID else { return }
                                    pickingID = c.id
                                    let alt = await SourceSwitchService.shared.resolve(candidate: c, itemID: iid)
                                    pickingID = nil
                                    onPick(alt)
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    CoverImage(url: c.book.coverUrl, sourceID: c.source.id, fallbackTitle: c.book.title)
                                        .frame(width: 44, height: 60).clipped().cornerRadius(4)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(c.book.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                        HStack(spacing: 6) {
                                            Text(c.source.name).font(.caption2).foregroundColor(.orange)
                                            if c.chapterCount > 0 {
                                                Text("第\(c.chapterIndex + 1)/\(c.chapterCount)集").font(.caption2).foregroundColor(.secondary)
                                            }
                                        }
                                    }
                                    Spacer()
                                    if pickingID == c.id {
                                        ProgressView()
                                    } else {
                                        Image(systemName: "chevron.right").foregroundColor(.secondary)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                            .disabled(pickingID != nil)
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("切换书源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { onPick(nil) }
                }
            }
            .task {
                let list = await SourceSwitchService.shared.listCandidates(
                    itemID: currentItemID, episodeURL: currentEpisodeURL, excludeSourceID: currentSourceID)
                candidates = list
                loading = false
            }
        }
    }
}
