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
    @State private var chapterFilter = ""   // 【v1.7.0】官方：筛选章节标题
    @State private var detailCoverUrl = ""  // 【v1.1.0】bookDetail 返回的真实封面
    @State private var initialEpisodes = 120 // 【v1.1.0】分批显示，滚动到底再扩容，避免 3977 集一次性渲染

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
            Section {
                HStack(spacing: 14) {
                    CoverImage(url: detailCoverUrl.isEmpty ? item.book.coverUrl : detailCoverUrl,
                               sourceID: item.sourceID, fallbackTitle: item.book.title)
                        .frame(width: 80, height: 110).clipped().cornerRadius(6)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.book.title).font(.headline)
                        Text(item.book.author.isEmpty ? item.sourceID : item.book.author)
                            .font(.caption).foregroundColor(.secondary)
                        Text("共 \(item.episodes.count) 集" + (item.isFinished ? " · 已完结" : ""))
                            .font(.caption2).foregroundColor(.secondary)
                    }
                }
            }
            Section {
                Button { reversed.toggle() } label: {
                    Label(reversed ? "正序显示" : "倒序显示", systemImage: "arrow.up.arrow.down")
                }
                Button { showBookSettings = true } label: {
                    Label("本书设置", systemImage: "gearshape")
                }
                // 【v1.7.0】官方：筛选章节标题
                TextField("筛选章节标题", text: $chapterFilter)
                    .textFieldStyle(.roundedBorder)
            }
            Section("目录（\(totalEpisodes) 集）") {
                if orderedEpisodes.isEmpty {
                    Text("没有匹配的章节").font(.caption).foregroundColor(.secondary)
                }
                ForEach(Array(orderedEpisodes.enumerated()), id: \.element.id) { idx, ep in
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
                    // 【v1.1.0】滚动到接近末尾时再扩容一批，丝滑加载长目录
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

    /// 【v1.1.0】进入详情页时后台拉真实封面：列表页 coverUrl 常为空/缩略，
    /// 只有 bookDetail 才带回正式封面。拿到后本地显示并回写书架，下次直接可用。
    private func loadRealCover() async {
        guard let source = registry.source(byID: item.sourceID) else { return }
        let bookURL = item.book.bookUrl
        let itemID = item.id
        let detail = await Task.detached {
            source.engine.bookDetail(source, bookUrl: bookURL, loadEpisodes: false)
        }.value
        if !detail.coverUrl.isEmpty {
            await MainActor.run {
                detailCoverUrl = detail.coverUrl
                library.updateCover(itemID: itemID, coverURL: detail.coverUrl)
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
