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

/// 书详情：加载章节 → 目录 → 播放（完整对齐 ssts 5.8.1 BookDetailScreen）
/// 【v1.2.0】补齐官方元素：作者/演播/状态三行 + 来源站点胶囊 + 开始播放大按钮
/// + 集数/搜索/正倒序 + 分段标签(全部/1-50/51-100) + 每集下载图标。
struct SourceBookDetailView: View {
    let sourceID: String
    let book: SstsBook
    @EnvironmentObject private var registry: SourceRegistry
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayerManager
    @State private var episodes: [SstsEpisode] = []
    @State private var loading = true
    @State private var intro = ""
    @State private var detailCoverUrl = ""
    @State private var detailAuthor = ""
    @State private var detailArtist = ""
    @State private var detailStatus = ""
    @State private var visibleCount = 120
    @State private var chapterFilter = ""
    @State private var reversed = false
    @State private var showSearch = false
    @State private var downloaded: Set<String> = []
    // 【v1.4.0】官方「更多菜单」：更换封面/刷新章节/搜索其它源/书签/下载全部/按区间下载
    @State private var showBookSettings = false
    // 【v1.1.28】删除死代码 showMoreMenu（官方「更多菜单」已用 ellipsis Menu 实现，该状态从未使用）
    @State private var showRangeDownload = false
    @State private var showChapterRule = false   // 【v1.1.28】章节规则
    @State private var showPrecache = false      // 【v1.1.28】批量预缓存
    @State private var rangeFrom = ""
    @State private var rangeTo = ""
    @State private var batchDownloading = false
    @State private var batchStatus = ""

    private var sourceName: String { registry.source(byID: sourceID)?.name ?? sourceID }
    private var itemID: String { "\(sourceID)||\(book.bookUrl)" }
    private var statusMenuText: String {
        let s = detailStatus.isEmpty ? book.status : detailStatus
        let status = s.isEmpty ? "连载中" : s
        // 【v1.1.31】书源 status 自带集数时不再重复拼接，避免「N集 · N集」
        if status.contains("集") { return "状态：\(status)" }
        return "状态：\(status) · \(episodes.count) 集"
    }

    /// 官方分段标签：全部 / 1-50 / 51-100 …（按 50 集一组）
    private var segments: [(label: String, range: ClosedRange<Int>?)] {
        guard !episodes.isEmpty else { return [] }
        var arr: [(String, ClosedRange<Int>?)] = [("全部", nil)]
        var start = 0
        while start < episodes.count {
            let end = min(start + 50, episodes.count) - 1
            arr.append(("\(start + 1)-\(end + 1)", start...end))
            start = end + 1
        }
        return arr
    }
    @State private var selectedSegment = 0

    /// 应用：章节规则 → 分段 → 搜索 → 正倒序
    private var displayEpisodes: [SstsEpisode] {
        // 【v1.1.28】先应用章节规则（对齐 5.8.1 ChapterRuleSheet），URL 不变
        let rule = ChapterRuleStore.shared.rule(for: itemID)
        var base = rule.mode == 0 ? episodes : ChapterRuleStore.shared.apply(itemID, to: episodes)
        if selectedSegment > 0, selectedSegment < segments.count, let range = segments[selectedSegment].range {
            base = Array(base[range])
        }
        let kw = chapterFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        if !kw.isEmpty { base = base.filter { $0.title.localizedCaseInsensitiveContains(kw) } }
        return reversed ? base.reversed() : base
    }

    private var visibleSlice: ArraySlice<SstsEpisode> { displayEpisodes.prefix(visibleCount) }

    /// 当前封面（详情 > 搜索兜底 > 列表）
    private var effectiveCover: String {
        if !detailCoverUrl.isEmpty { return detailCoverUrl }
        return book.coverUrl
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                // 顶部：封面 + 三行信息 + 来源胶囊（对齐官方）
                HStack(alignment: .top, spacing: 14) {
                    CoverImage(url: effectiveCover, sourceID: sourceID, fallbackTitle: book.title)
                        .frame(width: 104, height: 146).clipped().cornerRadius(8)
                    VStack(alignment: .leading, spacing: 7) {
                        Text(book.title).font(.title3.bold()).lineLimit(2)
                        infoRow(label: "作者", value: detailAuthor.isEmpty ? book.author : detailAuthor)
                        infoRow(label: "演播", value: detailArtist.isEmpty ? book.artist : detailArtist)
                        infoRow(label: "状态", value: detailStatus.isEmpty ? book.status : detailStatus)
                        // 来源站点胶囊（念音网 >）
                        HStack(spacing: 4) {
                            Image(systemName: "link.circle.fill").font(.caption)
                            Text(sourceName).font(.caption.weight(.medium))
                            Image(systemName: "chevron.right").font(.caption2)
                        }
                        .foregroundColor(.orange)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Color.orange.opacity(0.14))
                        .cornerRadius(12)
                    }
                }

                // 简介
                if !intro.isEmpty {
                    Text(intro).font(.subheadline).foregroundColor(.secondary).lineSpacing(4)
                }

                // 官方：开始播放大按钮
                Button {
                    if let first = displayEpisodes.first { Task { await playEpisode(first) } }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "play.fill")
                        Text("开始播放")
                    }
                    .font(.headline.bold()).foregroundColor(.white)
                    .frame(maxWidth: .infinity).frame(height: 46)
                    .background(Color.orange)
                    .cornerRadius(12)
                }
                .buttonStyle(.plain)
                .disabled(displayEpisodes.isEmpty)

                Divider()

                // 集数行 + 搜索 + 正倒序
                HStack {
                    Text("共 \(episodes.count) 集").font(.headline)
                    Spacer()
                    Button { showSearch.toggle() } label: { Image(systemName: "magnifyingglass") }
                    Button { reversed.toggle() } label: {
                        Image(systemName: "arrow.up.arrow.down")
                    }
                }
                if showSearch {
                    TextField("搜索章节标题", text: $chapterFilter)
                        .textFieldStyle(.roundedBorder)
                }

                // 官方分段标签
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(segments.indices, id: \.self) { i in
                            Button {
                                selectedSegment = i
                                visibleCount = 120
                            } label: {
                                Text(segments[i].label).font(.subheadline)
                                    .padding(.horizontal, 12).padding(.vertical, 6)
                                    .background(selectedSegment == i ? Color.orange : Color(.secondarySystemBackground))
                                    .foregroundColor(selectedSegment == i ? .white : .primary)
                                    .cornerRadius(14)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                // 目录列表（含每集下载图标）
                if loading {
                    HStack { Spacer(); ProgressView(); Text("正在加载目录…").font(.caption).foregroundColor(.secondary); Spacer() }
                } else {
                    ForEach(Array(visibleSlice.enumerated()), id: \.element.id) { idx, ep in
                        EpisodeRow(episode: ep, index: idx, sourceID: sourceID, book: book,
                                   allEpisodes: episodes, coverURL: effectiveCover,
                                   downloaded: downloaded.contains(ep.url)) { rowEp in
                            Task { await downloadEpisode(rowEp) }
                        }
                        .task {
                            if idx == visibleCount - 1 && visibleCount < displayEpisodes.count {
                                visibleCount = min(visibleCount + 120, displayEpisodes.count)
                            }
                        }
                    }
                    if visibleCount < displayEpisodes.count {
                        HStack { Spacer(); ProgressView().frame(maxWidth: 40); Text("已显示 \(visibleCount)/\(displayEpisodes.count)").font(.caption2).foregroundColor(.secondary); Spacer() }
                    }
                }
            }
            .padding()
        }
        .navigationTitle("书籍详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                // 收藏（对齐官方 ♡）
                Button {
                    library.addOrUpdate(sourceID: sourceID, book: withCover(book), episodes: episodes)
                } label: {
                    Image(systemName: library.containsTitle(book.title) ? "heart.fill" : "heart")
                        .foregroundColor(library.containsTitle(book.title) ? .orange : .primary)
                }
                // 【v1.4.0】官方「更多菜单」
                Menu {
                    // 状态行
                    Label(statusMenuText, systemImage: "info.circle")
                    Divider()
                    Button { showBookSettings = true } label: { Label("更换封面", systemImage: "photo") }
                    Button { Task { await refreshChapters() } } label: { Label("刷新章节", systemImage: "arrow.clockwise") }
                    Button { searchOtherSources() } label: { Label("搜索其它源", systemImage: "magnifyingglass") }
                    Button { showBookmarksForBook() } label: { Label("书签", systemImage: "bookmark") }
                    Button { Task { await downloadAll() } } label: { Label("下载全部章节", systemImage: "square.and.arrow.down") }
                    Button { showRangeDownload = true } label: { Label("按区间下载...", systemImage: "arrow.down.circle") }
                    // 【v1.1.28】批量预缓存 / 章节规则（对齐 5.8.1 PrecacheSheet / ChapterRuleSheet）
                    Button { showPrecache = true } label: { Label("批量预缓存...", systemImage: "bolt.horizontal") }
                    Button { showChapterRule = true } label: { Label("章节规则...", systemImage: "text.badge.star") }
                } label: {
                    Image(systemName: "ellipsis")
                }
            }
        }
        .sheet(isPresented: $showBookSettings) {
            BookSettingsSheet(itemID: itemID, bookTitle: book.title, defaultCover: effectiveCover)
                .environmentObject(BookPrefsStore.shared)
                .environmentObject(AppSettingsStore.shared)
                .environmentObject(library)
        }
        .sheet(isPresented: $showRangeDownload) {
            rangeDownloadSheet
        }
        // 【v1.1.28】章节规则 Sheet
        .sheet(isPresented: $showChapterRule) {
            ChapterRuleSheet(itemID: itemID, bookTitle: book.title, episodes: episodes)
        }
        // 【v1.1.28】批量预缓存 Sheet（用当前详情构造临时 LibraryItem）
        .sheet(isPresented: $showPrecache) {
            NavigationStack {
                PrecacheSheet(item: temporaryItem()).environmentObject(registry)
            }
        }
        .overlay(alignment: .bottom) {
            if batchDownloading {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(batchStatus).font(.caption)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(.regularMaterial).cornerRadius(20)
                .padding(.bottom, 12)
            }
        }
        .task { await loadDetail() }
    }

    /// 刷新章节：重新拉 bookDetail 覆盖目录，并写回书架（不丢进度）
    private func refreshChapters() async {
        guard let source = registry.source(byID: sourceID) else { return }
        let detail = await Task.detached {
            source.engine.bookDetail(source, bookUrl: book.bookUrl, loadEpisodes: true)
        }.value
        await MainActor.run {
            if !detail.episodes.isEmpty { episodes = detail.episodes }
            library.addOrUpdate(sourceID: sourceID, book: withCover(book), episodes: episodes)
            detailStatus = detail.status
        }
    }

    /// 搜索其它源：用书名跳到搜索 Tab（搜索框预填由通知携带）
    private func searchOtherSources() {
        NotificationCenter.default.post(name: .audiobookOpenSearchWithKeyword, object: book.title)
    }

    /// 书签：跳到书签 Tab
    private func showBookmarksForBook() {
        NotificationCenter.default.post(name: .audiobookOpenBookmarks, object: itemID)
    }

    /// 下载全部章节
    private func downloadAll() async {
        guard let source = registry.source(byID: sourceID), !episodes.isEmpty else { return }
        await MainActor.run { batchDownloading = true; batchStatus = "下载 0/\(episodes.count)" }
        for (i, ep) in episodes.enumerated() {
            let info = await Task.detached { source.engine.audioInfo(source, episodeUrl: ep.url) }.value
            if !info.url.isEmpty {
                let local = await AudioFileCache.shared.ensureLocalFile(url: info.url, headers: info.headers, ext: ".mp3")
                if let local {
                    await MainActor.run {
                        DownloadStore.shared.add(episodeURL: ep.url, title: ep.title,
                                                 bookTitle: book.title, sourceID: sourceID, localFile: local)
                    }
                }
            }
            let n = i + 1
            if n % 5 == 0 || n == episodes.count {
                await MainActor.run { batchStatus = "下载 \(n)/\(episodes.count)" }
            }
        }
        await MainActor.run {
            batchDownloading = false
            downloaded = Set(episodes.map { $0.url })
        }
    }

    /// 按区间下载 Sheet
    private var rangeDownloadSheet: some View {
        NavigationStack {
            Form {
                Section("下载区间（第 N 集 至 第 M 集）") {
                    TextField("起始集，如 1", text: $rangeFrom).keyboardType(.numberPad)
                    TextField("结束集，如 50", text: $rangeTo).keyboardType(.numberPad)
                }
                Section {
                    Button("开始下载") {
                        let from = (Int(rangeFrom) ?? 1) - 1
                        let to = (Int(rangeTo) ?? episodes.count) - 1
                        showRangeDownload = false
                        Task { await downloadRange(from: max(0, from), to: min(episodes.count - 1, to)) }
                    }
                    .disabled(episodes.isEmpty)
                }
            }
            .navigationTitle("按区间下载")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { showRangeDownload = false } } }
        }
        .presentationDetents([.medium])
    }

    private func downloadRange(from: Int, to: Int) async {
        guard let source = registry.source(byID: sourceID), from <= to else { return }
        let targets = Array(episodes[from...to])
        await MainActor.run { batchDownloading = true; batchStatus = "下载 0/\(targets.count)" }
        for (i, ep) in targets.enumerated() {
            if DownloadStore.shared.isPaused { break }   // 【v1.1.26】暂停全部
            let info = await Task.detached { source.engine.audioInfo(source, episodeUrl: ep.url) }.value
            if !info.url.isEmpty {
                let local = await AudioFileCache.shared.ensureLocalFile(url: info.url, headers: info.headers, ext: ".mp3")
                if let local {
                    await MainActor.run {
                        DownloadStore.shared.add(episodeURL: ep.url, title: ep.title,
                                                 bookTitle: book.title, sourceID: sourceID, localFile: local)
                    }
                }
            }
            let n = i + 1
            if n % 5 == 0 || n == targets.count {
                await MainActor.run { batchStatus = "下载 \(n)/\(targets.count)" }
            }
        }
        await MainActor.run {
            batchDownloading = false
            for ep in targets { downloaded.insert(ep.url) }
        }
    }

    private func infoRow(label: String, value: String) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.caption).foregroundColor(.secondary)
            Text(value.isEmpty ? "—" : value).font(.caption).foregroundColor(.primary).lineLimit(1)
        }
    }

    private func withCover(_ b: SstsBook) -> SstsBook {
        var x = b
        if x.coverUrl.isEmpty { x.coverUrl = effectiveCover }
        return x
    }

    /// 【v1.1.28】发现页详情构造临时 LibraryItem，供批量预缓存使用（真实分集列表）
    private func temporaryItem() -> LibraryItem {
        let lastURL = library.items.first(where: { $0.id == itemID })?.lastPlayedEpisodeURL ?? ""
        return LibraryItem(sourceID: sourceID, book: withCover(book), episodes: episodes,
                           lastPlayedEpisodeURL: lastURL)
    }

    private func loadDetail() async {
        guard let source = registry.source(byID: sourceID) else { loading = false; return }
        let bUrl = book.bookUrl
        let bTitle = book.title
        let detail = await Task.detached {
            source.engine.bookDetail(source, bookUrl: bUrl, loadEpisodes: true)
        }.value
        episodes = detail.episodes
        intro = detail.intro.isEmpty ? book.intro : detail.intro
        detailAuthor = detail.author
        detailArtist = detail.artist
        detailStatus = detail.status
        if !detail.coverUrl.isEmpty {
            detailCoverUrl = detail.coverUrl
        } else if book.coverUrl.isEmpty {
            // 【v1.2.0】封面兜底：guoguo 系 bookDetail 不返回封面，
            // 用书名单源搜索拿真实封面（search 的 img.absUrl('src')）。
            let cover = await Task.detached { () -> String in
                let res = source.engine.search(source, keywords: bTitle, page: 1)
                if let exact = res.books.first(where: { $0.bookUrl == bUrl }), !exact.coverUrl.isEmpty { return exact.coverUrl }
                if let fuzzy = res.books.first(where: { $0.title.contains(bTitle) || bTitle.contains($0.title) }), !fuzzy.coverUrl.isEmpty { return fuzzy.coverUrl }
                return res.books.first?.coverUrl ?? ""
            }.value
            if !cover.isEmpty { detailCoverUrl = cover }
        }
        loading = false
    }

    private func playEpisode(_ ep: SstsEpisode) async {
        guard let source = registry.source(byID: sourceID) else { return }
        let info = await Task.detached { source.engine.audioInfo(source, episodeUrl: ep.url) }.value
        let itemID = "\(sourceID)||\(book.bookUrl)"
        library.addOrUpdate(sourceID: sourceID, book: withCover(book), episodes: episodes)
        let resume = library.progress(for: itemID, episodeURL: ep.url)
        let cover = effectiveCover
        await MainActor.run {
            player.play(url: info.url, title: ep.title, headers: info.headers,
                        itemID: itemID, episodeURL: ep.url, resumeAt: resume, coverURL: cover)
        }
    }

    /// 单集下载：解析音频地址 → 缓存到本地 → 标记已下载
    private func downloadEpisode(_ ep: SstsEpisode) async {
        guard let source = registry.source(byID: sourceID) else { return }
        let info = await Task.detached { source.engine.audioInfo(source, episodeUrl: ep.url) }.value
        guard !info.url.isEmpty else { return }
        let local = await AudioFileCache.shared.ensureLocalFile(url: info.url, headers: info.headers, ext: ".mp3")
        if let local {
            await MainActor.run {
                DownloadStore.shared.add(episodeURL: ep.url, title: ep.title,
                                         bookTitle: book.title, sourceID: sourceID, localFile: local)
                downloaded.insert(ep.url)
            }
        }
    }
}

struct EpisodeRow: View {
    let episode: SstsEpisode
    let index: Int
    let sourceID: String
    let book: SstsBook
    let allEpisodes: [SstsEpisode]   // 完整目录，用于播放即入库
    var coverURL: String = ""
    var downloaded: Bool = false
    var onDownload: ((SstsEpisode) -> Void)? = nil
    @EnvironmentObject private var registry: SourceRegistry
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var radios: RadioStore

    /// 【v1.4.0】当前播放集高亮 + 已听完/听至进度（对齐 5.8.1 章节行）
    private var isCurrent: Bool { player.currentEpisodeURL == episode.url && !episode.live }
    private var itemID: String { "\(sourceID)||\(book.bookUrl)" }

    var body: some View {
        HStack(spacing: 10) {
            Button {
                Task { await playEpisode() }
            } label: {
                HStack(spacing: 8) {
                    if isCurrent && player.isPlaying {
                        HStack(spacing: 2) {
                            ForEach(0..<3, id: \.self) { _ in Capsule().fill(Color.orange).frame(width: 2, height: 10) }
                        }.frame(width: 16)
                    } else {
                        Image(systemName: episode.live ? "radio" : (isCurrent ? "play.circle.fill" : "play.circle"))
                            .foregroundColor(.orange).frame(width: 16)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(episode.title)
                            .font(.subheadline)
                            .foregroundColor(isCurrent ? .orange : .primary)
                            .lineLimit(1)
                        if isCurrent && player.duration > 0 && player.currentTime > 0 {
                            Text("听至 \(fmtClock(player.currentTime)) · \(Int(player.currentTime / player.duration * 100))%")
                                .font(.caption2).foregroundColor(.orange)
                        } else if library.isFinished(itemID: itemID) {
                            Text("已听完").font(.caption2).foregroundColor(.green)
                        } else if !episode.broadcastDate.isEmpty {
                            Text(episode.broadcastDate).font(.caption2).foregroundColor(.secondary)
                        } else {
                            let progress = library.progress(for: itemID, episodeURL: episode.url)
                            if progress > 0 { Text("已听 \(fmtClock(progress))").font(.caption2).foregroundColor(.secondary) }
                        }
                    }
                    Spacer()
                }
            }
            .buttonStyle(.plain)
            // 【v1.2.0】官方：每集下载图标
            if !episode.live, let onDownload {
                Button { onDownload(episode) } label: {
                    Image(systemName: downloaded ? "arrow.down.circle.fill" : "arrow.down.circle")
                        .foregroundColor(downloaded ? .green : .secondary)
                }
                .buttonStyle(.plain)
            }
            // 直播节目收藏到「我的电台」
            if episode.live {
                Button {
                    let station = RadioStation(title: episode.title, episodeURL: episode.url,
                                               sourceID: sourceID, coverURL: coverURL.isEmpty ? book.coverUrl : coverURL,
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

    private func fmtClock(_ t: TimeInterval) -> String {
        guard t.isFinite && t >= 0 else { return "0分0秒" }
        return "\(Int(t) / 60)分\(Int(t) % 60)秒"
    }

    private func playEpisode() async {
        guard let source = registry.source(byID: sourceID) else { return }
        if player.currentURL == episode.url && player.isPlaying { player.pause(); return }
        let info = await Task.detached { source.engine.audioInfo(source, episodeUrl: episode.url) }.value
        let itemID = "\(sourceID)||\(book.bookUrl)"
        // 【v1.8.0】播放即入库（带完整目录）：保证下一集/选集/续播有数据，即使未点「加入书架」
        library.addOrUpdate(sourceID: sourceID, book: book, episodes: allEpisodes)
        let resume = library.progress(for: itemID, episodeURL: episode.url)
        let pref = BookPrefsStore.shared.pref(for: itemID)
        let baseCover = coverURL.isEmpty ? book.coverUrl : coverURL
        let cover = pref.coverOverride.isEmpty ? baseCover : pref.coverOverride
        player.play(url: info.url, title: episode.title, headers: info.headers,
                    itemID: itemID, episodeURL: episode.url, resumeAt: resume,
                    coverURL: cover)
        if pref.speed > 0 { player.setRate(pref.speed) }
    }
}
