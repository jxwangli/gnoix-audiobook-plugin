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

    var body: some View {
        List {
            // 顶部：封面 + 作者/演播/状态三行 + 来源胶囊（对齐官方 5.8.1）
            Section {
                HStack(spacing: 14) {
                    CoverImage(url: effectiveCover, sourceID: item.sourceID, fallbackTitle: item.book.title)
                        .frame(width: 84, height: 118).clipped().cornerRadius(6)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.book.title).font(.headline).lineLimit(2)
                        bookInfoRow("作者", item.book.author)
                        bookInfoRow("演播", detailArtist.isEmpty ? item.book.artist : detailArtist)
                        bookInfoRow("状态", item.statusText)
                        HStack(spacing: 3) {
                            Image(systemName: "link.circle.fill").font(.caption2)
                            Text(sourceName).font(.caption2.weight(.medium))
                        }
                        .foregroundColor(.orange)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Color.orange.opacity(0.14)).cornerRadius(10)
                    }
                }
                // 官方：开始播放大按钮
                Button {
                    if let ep = orderedEpisodes.first { Task { await playEpisode(ep) } }
                } label: {
                    HStack(spacing: 8) { Image(systemName: "play.fill"); Text("开始播放") }
                        .font(.subheadline.bold()).foregroundColor(.white)
                        .frame(maxWidth: .infinity).frame(height: 40).background(Color.orange).cornerRadius(10)
                }
                .buttonStyle(.plain)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }
            Section {
                Button { reversed.toggle() } label: {
                    Label(reversed ? "正序显示" : "倒序显示", systemImage: "arrow.up.arrow.down")
                }
                Button { showBookSettings = true } label: {
                    Label("本书设置", systemImage: "gearshape")
                }
                Button { showSearch.toggle() } label: {
                    Label(showSearch ? "收起搜索" : "搜索章节", systemImage: "magnifyingglass")
                }
                if showSearch {
                    TextField("筛选章节标题", text: $chapterFilter).textFieldStyle(.roundedBorder)
                }
            }
            Section("目录（\(totalEpisodes) 集）") {
                if orderedEpisodes.isEmpty {
                    Text("没有匹配的章节").font(.caption).foregroundColor(.secondary)
                }
                ForEach(Array(orderedEpisodes.enumerated()), id: \.element.id) { idx, ep in
                    HStack(spacing: 8) {
                        Button {
                            Task { await playEpisode(ep) }
                        } label: {
                            HStack {
                                Image(systemName: player.currentEpisodeURL == ep.url && player.isPlaying ? "pause.circle.fill" : "play.circle")
                                    .foregroundColor(.orange)
                                Text("\(idx + 1). \(ep.title)").font(.subheadline).foregroundColor(.primary).lineLimit(1)
                                Spacer()
                                let p = item.episodeProgress[ep.url] ?? 0
                                if p > 0 { Text("已听 \(Int(p))s").font(.caption2).foregroundColor(.secondary) }
                            }
                        }
                        .buttonStyle(.plain)
                        // 【v1.2.0】官方：每集下载图标
                        Button { Task { await downloadEpisode(ep) } } label: {
                            Image(systemName: downloaded.contains(ep.url) ? "arrow.down.circle.fill" : "arrow.down.circle")
                                .foregroundColor(downloaded.contains(ep.url) ? .green : .secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .task {
                        if idx == orderedEpisodes.count - 1 && initialEpisodes < totalEpisodes {
                            initialEpisodes = min(initialEpisodes + 120, totalEpisodes)
                        }
                    }
                }
                if initialEpisodes < totalEpisodes {
                    HStack { Spacer(); ProgressView().frame(maxWidth: 40); Text("已显示 \(initialEpisodes)/\(totalEpisodes)").font(.caption2).foregroundColor(.secondary); Spacer() }
                }
            }
        }
        .navigationTitle(item.book.title)
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadRealCover() }
        .sheet(isPresented: $showBookSettings) {
            BookSettingsSheet(itemID: item.id, bookTitle: item.book.title, defaultCover: item.book.coverUrl)
                .environmentObject(bookPrefs)
                .environmentObject(settings)
                .environmentObject(library)
        }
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
        if local != nil { await MainActor.run { downloaded.insert(ep.url) } }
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
