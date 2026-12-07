import SwiftUI

/// 分类浏览器：categoryMenus → tab → categoryPage，滚动到底加载下一页（对齐 ssts）
struct CategoryBrowserView: View {
    @EnvironmentObject private var registry: SourceRegistry
    @State private var selectedSourceID: String?
    @State private var menus: [SstsCategoryMenu] = []
    @State private var selectedTab: SstsCategoryTab?
    @State private var books: [SstsBook] = []
    @State private var nextURL = ""
    @State private var loading = false
    @State private var showSourcePicker = false
    @State private var gridMode = false

    private var sources: [SstsSource] { registry.allSources }
    private var currentSourceName: String {
        sources.first { $0.id == selectedSourceID }?.name ?? "选择书源"
    }

    var body: some View {
        VStack(spacing: 0) {
            // 【v1.6.0】对齐 5.8.1：源名带下拉箭头 + 搜索/网格/刷新图标
            HStack(spacing: 12) {
                Button {
                    showSourcePicker = true
                } label: {
                    HStack(spacing: 4) {
                        Text(currentSourceName).font(.title3.bold())
                        Image(systemName: "chevron.down").font(.caption)
                    }.foregroundColor(.primary)
                }
                .buttonStyle(.plain)
                Spacer()
                Button { NotificationCenter.default.post(name: .audiobookOpenSearch, object: nil) } label: {
                    Image(systemName: "magnifyingglass")
                }
                Button { gridMode.toggle() } label: {
                    Image(systemName: gridMode ? "list.bullet" : "square.grid.2x2")
                }
                Button { if let s = sources.first(where: { $0.id == selectedSourceID }) { loadMenus(for: s) } } label: {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .padding(.horizontal).padding(.vertical, 8)
            .actionSheet(isPresented: $showSourcePicker) {
                ActionSheet(title: Text("选择书源"), buttons:
                    sources.map { s in
                        .default(Text(s.name)) {
                            selectedSourceID = s.id
                            loadMenus(for: s)
                        }
                    } + [.cancel(Text("取消"))])
            }

            if menus.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "square.grid.2x2").font(.system(size: 44)).foregroundColor(.secondary)
                    Text("该源没有分类").font(.subheadline).foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // 分类 tab
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(menus.flatMap { $0.tabs }, id: \.id) { tab in
                            Button {
                                selectedTab = tab
                                books = []
                                nextURL = tab.url
                                loadPage(url: tab.url)
                            }                             label: {
                                Text(tab.title)
                                    .font(.subheadline)
                                    .padding(.horizontal, 14).padding(.vertical, 7)
                                    // 【v1.7.0】官方：选中项为实心橙色胶囊
                                    .background(selectedTab?.id == tab.id ? Color.orange : Color(.secondarySystemBackground))
                                    .foregroundColor(selectedTab?.id == tab.id ? .white : .primary)
                                    .cornerRadius(16)
                            }
                        }
                    }
                    .padding(.horizontal)
                }

                Group {
                    if gridMode {
                        ScrollView {
                            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                                ForEach(books) { book in
                                    NavigationLink(value: BookRoute(sourceID: selectedSourceID ?? "", book: book)) {
                                        VStack(spacing: 6) {
                                            CoverImage(url: book.coverUrl, sourceID: selectedSourceID ?? "", fallbackTitle: book.title)
                                                .frame(width: 120, height: 160).clipped().cornerRadius(6)
                                            Text(book.title).font(.caption).lineLimit(1)
                                        }
                                    }
                                    .task {
                                        if book == books.last && !nextURL.isEmpty && !loading { loadPage(url: nextURL) }
                                    }
                                }
                            }.padding()
                            if loading { ProgressView().frame(maxWidth: .infinity) }
                        }
                    } else {
                        List {
                            ForEach(books) { book in
                                NavigationLink(value: BookRoute(sourceID: selectedSourceID ?? "", book: book)) {
                                    BookRow(book: book, sourceName: "", sourceID: selectedSourceID ?? "")
                                }
                                .task {
                                    if book == books.last && !nextURL.isEmpty && !loading { loadPage(url: nextURL) }
                                }
                            }
                            if loading { ProgressView().frame(maxWidth: .infinity) }
                        }
                    }
                }
                .navigationDestination(for: BookRoute.self) { route in
                    SourceBookDetailView(sourceID: route.sourceID, book: route.book)
                }
            }
        }
        .onAppear { ensureSourceSelected() }
        // 兜底：源注册表可能在子视图 onAppear 之后才填充（如从网址异步导入）。
        // 监听源数量变化，首次出现源时自动选中并加载，避免"发现页没数据"。
        .onReceive(registry.objectWillChange) { _ in
            ensureSourceSelected()
        }
    }

    private func ensureSourceSelected() {
        // 当前选中的源已失效（如插件被删除）或尚未选中时，重新挑选第一个可用源
        if let current = selectedSourceID, sources.contains(where: { $0.id == current }) { return }
        if let first = sources.first {
            selectedSourceID = first.id
            loadMenus(for: first)
        } else {
            // 源被清空则重置界面
            selectedSourceID = nil
            menus = []
            books = []
        }
    }

    private func loadMenus(for source: SstsSource) {
        menus = []
        books = []
        selectedTab = nil
        nextURL = ""
        let sourceID = source.id
        Task.detached {
            let menus = source.engine.categoryMenus(source)
            await MainActor.run {
                // 防止竞态：仅当结果仍属于当前选中的源时才应用
                guard self.selectedSourceID == sourceID else { return }
                self.menus = menus
            }
        }
    }

    private func loadPage(url: String) {
        guard let id = selectedSourceID, let source = registry.source(byID: id) else { return }
        loading = true
        Task.detached {
            let result = source.engine.categoryPage(source, url: url)
            await MainActor.run {
                self.books.append(contentsOf: result.books)
                self.nextURL = result.nextUrl
                self.loading = false
            }
        }
    }
}

/// 书详情：加载章节 → 目录 → 播放（对齐 ssts 的 bookDetail + audio）
struct SourceBookDetailView: View {
    let sourceID: String
    let book: SstsBook
    @EnvironmentObject private var registry: SourceRegistry
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayerManager
    @State private var episodes: [SstsEpisode] = []
    @State private var loading = true
    @State private var intro = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 14) {
                    CoverImage(url: book.coverUrl, sourceID: sourceID, fallbackTitle: book.title)
                        .frame(width: 100, height: 140).clipped().cornerRadius(8)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(book.title).font(.title3.bold())
                        Text(book.author).font(.subheadline).foregroundColor(.secondary)
                        Text(book.status).font(.caption).foregroundColor(.secondary)
                        HStack {
                            Button {
                                library.addOrUpdate(sourceID: sourceID, book: book, episodes: episodes)
                            } label: {
                                Label(library.contains(sourceID: sourceID, bookURL: book.bookUrl) ? "已在书架" : "加入书架",
                                      systemImage: library.contains(sourceID: sourceID, bookURL: book.bookUrl) ? "checkmark" : "plus")
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
                if !intro.isEmpty { Text(intro).font(.body).foregroundColor(.secondary) }

                Divider()
                Text("目录（\(episodes.count) 集）").font(.headline)

                if loading { ProgressView() } else {
                    ForEach(Array(episodes.enumerated()), id: \.element.id) { idx, ep in
                        EpisodeRow(episode: ep, index: idx, sourceID: sourceID, book: book)
                    }
                }
            }
            .padding()
        }
        .navigationTitle("书籍详情")
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadDetail() }
        .onReceive(NotificationCenter.default.publisher(for: .audiobookNextEpisode)) { _ in
            playNextEpisode()
        }
    }

    /// 迷你播放器「下一集」：从当前播放分集往后找一集
    private func playNextEpisode() {
        guard let current = player.currentEpisodeURL,
              let idx = episodes.firstIndex(where: { $0.url == current }),
              idx + 1 < episodes.count else { return }
        let next = episodes[idx + 1]
        Task {
            guard let source = registry.source(byID: sourceID) else { return }
            let info = await Task.detached { source.engine.audioInfo(source, episodeUrl: next.url) }.value
            let itemID = "\(sourceID)||\(book.bookUrl)"
            let resume = library.progress(for: itemID, episodeURL: next.url)
            await MainActor.run {
                player.play(url: info.url, title: next.title, headers: info.headers,
                            itemID: itemID, episodeURL: next.url, resumeAt: resume,
                            coverURL: book.coverUrl)
            }
        }
    }

    private func loadDetail() async {
        guard let source = registry.source(byID: sourceID) else { loading = false; return }
        let detail = await Task.detached { source.engine.bookDetail(source, bookUrl: self.book.bookUrl, loadEpisodes: true) }.value
        episodes = detail.episodes
        intro = detail.intro.isEmpty ? book.intro : detail.intro
        loading = false
    }
}

struct EpisodeRow: View {
    let episode: SstsEpisode
    let index: Int
    let sourceID: String
    let book: SstsBook
    @EnvironmentObject private var registry: SourceRegistry
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var radios: RadioStore

    var body: some View {
        HStack {
            Button {
                Task { await playEpisode() }
            } label: {
                HStack {
                    Image(systemName: episode.live ? "radio" : (player.currentEpisodeURL == episode.url && player.isPlaying ? "pause.circle.fill" : "play.circle"))
                        .foregroundColor(.orange)
                    VStack(alignment: .leading) {
                        Text(episode.title).font(.subheadline).lineLimit(1)
                        if !episode.broadcastDate.isEmpty {
                            Text("\(episode.broadcastDate)").font(.caption2).foregroundColor(.secondary)
                        }
                    }
                    Spacer()
                    let progress = library.progress(for: "\(sourceID)||\(book.bookUrl)", episodeURL: episode.url)
                    if progress > 0 { Text("已听 \(Int(progress))s").font(.caption2).foregroundColor(.secondary) }
                }
            }
            .buttonStyle(.plain)
            // 【v1.5.0】直播节目收藏到「我的电台」
            if episode.live {
                Button {
                    let station = RadioStation(title: episode.title, episodeURL: episode.url,
                                               sourceID: sourceID, coverURL: book.coverUrl,
                                               bookTitle: book.title)
                    radios.add(station)
                } label: {
                    Image(systemName: radios.contains(episode.url) ? "bookmark.fill" : "bookmark")
                        .foregroundColor(.orange)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 6)
    }

    private func playEpisode() async {
        guard let source = registry.source(byID: sourceID) else { return }
        if player.currentURL == episode.url && player.isPlaying { player.pause(); return }
        let info = await Task.detached { source.engine.audioInfo(source, episodeUrl: episode.url) }.value
        let itemID = "\(sourceID)||\(book.bookUrl)"
        let resume = library.progress(for: itemID, episodeURL: episode.url)
        player.play(url: info.url, title: episode.title, headers: info.headers,
                    itemID: itemID, episodeURL: episode.url, resumeAt: resume,
                    coverURL: book.coverUrl)
    }
}
