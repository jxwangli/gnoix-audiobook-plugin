import SwiftUI

/// 【v1.1.13】详情页 / 全屏整页目录：对齐 5.8.1「详情页」。
/// 三个入口统一到本页：①书架/最近播放点书名 ②播放页右上角目录 ③半屏目录「详情页」按钮。
/// 截图样式：顶部 < / 红心 / ...；标题「共 N 集」+ 定位/搜索/倒序；分段标签；
/// 章节行【无序号】+ 右侧下载箭头 + 当前集波形；底部固定迷你播放条。
/// 【v1.1.13】不再内置 NavigationStack：由调用方提供导航容器（书架是 push，播放页是 cover 内包一层）。
struct FullChapterListView: View {
    /// 从书架/详情页跳入时指定书；nil = 用当前正在播放的书（播放页右上角入口）
    let focusItem: LibraryItem?
    /// 【v1.1.15】true=被 push 进已有 NavigationStack（书架点名/半屏详情页按钮）。
    /// 此时底层已有全局 MiniPlayer、系统返回按钮、插件 TabBar，本页须关掉自带的那几份，避免重叠。
    /// false=被 fullScreenCover 全屏呈现（播放页右上角目录），底层被盖住，保持自带 mini player + 返回箭头。
    let embedded: Bool
    init(focusItem: LibraryItem? = nil, embedded: Bool = false) {
        self.focusItem = focusItem
        self.embedded = embedded
    }

    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var registry: SourceRegistry
    @EnvironmentObject private var bookPrefs: BookPrefsStore
    @EnvironmentObject private var settings: AppSettingsStore
    @Environment(\.dismiss) private var dismiss

    @State private var reversed = false
    @State private var showSearch = false
    @State private var chapterFilter = ""
    @State private var selectedSegment = 0
    @State private var downloaded: Set<String> = []
    @State private var locateTick = 0   // 定位按钮：点击后滚动到当前播放集
    // 「...」更多菜单相关（自 BookDetailView 迁入，避免功能丢失）
    @State private var showBookSettings = false
    @State private var showRangeDownload = false
    @State private var showChapterRule = false   // 【v1.1.28】章节规则 Sheet
    @State private var showPrecache = false      // 【v1.1.28】批量预缓存 Sheet
    @State private var rangeFrom = ""
    @State private var rangeTo = ""
    @State private var batchStatus = ""
    // 【v1.1.19】5.8.1 整页详情顶部卡片：真实封面/演播后台补全
    @State private var detailCoverUrl = ""
    @State private var detailArtist = ""

    private var item: LibraryItem? { focusItem ?? library.items.first { $0.id == player.currentItemID } }

    /// 【v1.1.31】菜单状态行：书源 status 常自带「已完结 · N集」，若再拼一次集数会显示成「N集 · N集」重复。
    /// 已含「集」字则直接用 statusText，否则补集数。纯函数，避免重复显示。
    private var menuStatusText: String {
        let s = item?.statusText ?? ""
        if s.contains("集") { return "状态：\(s)" }
        return "状态：\(s) · \(item?.episodes.count ?? 0) 集"
    }

    /// 【v1.1.28】应用章节规则后的目录（对齐 5.8.1 ChapterRuleSheet）：
    /// 只影响标题显示/过滤/排除，章节 URL 不变，播放/下载/进度不受影响。
    private var effectiveEpisodes: [SstsEpisode] {
        guard let item else { return [] }
        let rule = ChapterRuleStore.shared.rule(for: item.id)
        return rule.mode == 0 ? item.episodes : ChapterRuleStore.shared.apply(item.id, to: item.episodes)
    }

    /// 【v1.1.19】有效封面（后台补全优先）
    private var effectiveCover: String {
        if !detailCoverUrl.isEmpty { return detailCoverUrl }
        return item?.book.coverUrl ?? ""
    }
    private var sourceName: String {
        guard let item else { return "" }
        return registry.source(byID: item.sourceID)?.name ?? item.sourceID
    }
    /// 【v1.1.25】本书续播目标集 URL：当前播放集只有确实属于本书时才优先，
    /// 否则（底部迷你条正在播别的书）一律用本书自己的最近播放记录，避免串书导致回退第一集。
    private func resumeTargetURL(_ item: LibraryItem) -> String {
        let cur = player.currentEpisodeURL ?? ""
        if !cur.isEmpty, item.episodes.contains(where: { $0.url == cur }) { return cur }
        return item.lastPlayedEpisodeURL
    }

    /// 上次听到第几集（当前集优先，否则用书架记录的最后播放集）
    private var lastPlayedIndex: Int {
        guard let item else { return 0 }
        let target = resumeTargetURL(item)
        guard !target.isEmpty, let idx = item.episodes.firstIndex(where: { $0.url == target }) else { return 0 }
        return idx + 1
    }

    /// 定位到当前播放集在完整目录里的序号（1-based）
    private var currentIndex: Int {
        guard let item, let url = player.currentEpisodeURL,
              item.episodes.contains(where: { $0.url == url }) else { return 0 }
        return (item.episodes.firstIndex { $0.url == url } ?? -1) + 1
    }

    /// 官方分段标签：全部 / 1-50 / 51-100 …（基于规则处理后的章节）
    private var segments: [(label: String, range: ClosedRange<Int>?)] {
        let eps = effectiveEpisodes
        guard !eps.isEmpty else { return [] }
        var arr: [(String, ClosedRange<Int>?)] = [("全部", nil)]
        var start = 0
        while start < eps.count {
            let end = min(start + 50, eps.count) - 1
            arr.append(("\(start + 1)-\(end + 1)", start...end))
            start = end + 1
        }
        return arr
    }

    private struct EpisodePair: Identifiable {
        let idx: Int
        let ep: SstsEpisode
        var id: String { ep.url }
    }

    private var filteredEpisodes: [EpisodePair] {
        let eps = effectiveEpisodes
        guard !eps.isEmpty else { return [] }
        let kw = chapterFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        var pairs = eps.enumerated().filter { _, ep in
            kw.isEmpty || ep.title.localizedCaseInsensitiveContains(kw)
        }
        if selectedSegment > 0, selectedSegment < segments.count, let range = segments[selectedSegment].range {
            pairs = pairs.filter { range.contains($0.offset) }
        }
        let mapped = pairs.map { EpisodePair(idx: $0.offset + 1, ep: $0.element) }
        return reversed ? Array(mapped.reversed()) : mapped
    }

    var body: some View {
        VStack(spacing: 0) {
            if let item {
                ScrollViewReader { proxy in
                    List {
                        // 【v1.1.19】5.8.1 整页详情顶部：封面 + 书名/作者/演播/状态 + 来源胶囊 + 简介 + 继续播放
                        Section {
                            HStack(alignment: .top, spacing: 14) {
                                CoverImage(url: effectiveCover, sourceID: item.sourceID, fallbackTitle: item.book.title)
                                    .frame(width: 96, height: 128).clipped().cornerRadius(6)
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(item.book.title).font(.headline).lineLimit(2)
                                    infoRow("作者", item.book.author)
                                    infoRow("演播", detailArtist.isEmpty ? item.book.artist : detailArtist)
                                    infoRow("状态", item.statusText)
                                    HStack(spacing: 3) {
                                        Image(systemName: "link.circle.fill").font(.caption2)
                                        Text(sourceName).font(.caption2.weight(.medium))
                                    }
                                    .foregroundColor(.orange)
                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                    .background(Color.orange.opacity(0.14)).cornerRadius(10)
                                }
                            }
                            // 简介（5.8.1 整页详情在按钮上方显示一段简介）
                            if !item.book.intro.isEmpty {
                                Text(item.book.intro).font(.caption).foregroundColor(.secondary)
                                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                            }
                            // 【v1.1.24】按播放记录区分文案：没播过→"开始播放"，有记录→"继续播放"
                            Button {
                                Task { await resumePlay(item: item) }
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "play.fill")
                                    Text(item.lastPlayedEpisodeURL.isEmpty ? "开始播放" : "继续播放")
                                }
                                    .font(.subheadline.bold()).foregroundColor(.white)
                                    .frame(maxWidth: .infinity).frame(height: 40).background(Color.orange).cornerRadius(10)
                            }
                            .buttonStyle(.plain)
                            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 0, trailing: 0))
                            if lastPlayedIndex > 0 {
                                Text("上次听到：第\(lastPlayedIndex)集")
                                    .font(.caption2).foregroundColor(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .center)
                            }
                        }
                        // 【v1.1.19】共 N 集 + 定位/搜索/倒序（对齐 5.8.1：标题与图标在页内，不在导航栏）
                        Section {
                            HStack {
                                Text("共 \(effectiveEpisodes.count) 集").font(.subheadline.bold())
                                if ChapterRuleStore.shared.rule(for: item.id).mode != 0 {
                                    Text("· 已应用章节规则").font(.caption2).foregroundColor(.orange)
                                }
                                Spacer()
                                Button { locateTick += 1 } label: { Image(systemName: "scope") }
                                Button { showSearch.toggle() } label: { Image(systemName: "magnifyingglass") }
                                Button { reversed.toggle() } label: { Image(systemName: "arrow.up.arrow.down") }
                                // 【v1.1.28】章节规则入口（对齐 5.8.1 ChapterRuleSheet）
                                Button { showChapterRule = true } label: { Image(systemName: "text.badge.star") }
                            }
                        }
                        // 分段标签（官方胶囊，横向滚动）
                        if segments.count > 1 {
                            Section {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 8) {
                                        ForEach(segments.indices, id: \.self) { i in
                                            Button { selectedSegment = i } label: {
                                                Text(segments[i].label).font(.caption)
                                                    .padding(.horizontal, 12).padding(.vertical, 6)
                                                    .background(selectedSegment == i ? Color.orange.opacity(0.18) : Color(.secondarySystemBackground))
                                                    .foregroundColor(selectedSegment == i ? .orange : .primary)
                                                    .overlay(Capsule().stroke(Color.orange, lineWidth: selectedSegment == i ? 1.5 : 0))
                                                    .cornerRadius(14)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                            }
                        }
                        if showSearch {
                            Section {
                                TextField("筛选章节标题", text: $chapterFilter).textFieldStyle(.roundedBorder)
                            }
                        }
                        // 章节行：官方整页目录【无序号】+ 右侧下载箭头 + 当前集波形
                        Section {
                            ForEach(filteredEpisodes) { pair in
                                chapterRow(pair.ep, item: item)
                                    .id(pair.ep.url)
                            }
                        }
                    }
                    .listStyle(.plain)
                    .onAppear {
                        locateCurrent(proxy)
                        // 【v1.1.27】从下载记录加载本书已下载集，章节右侧显示橙色对勾（对齐 5.8.1）
                        let localIDs = Set(DownloadStore.shared.items
                            .filter { $0.sourceID == item.sourceID && $0.bookTitle == item.book.title }
                            .map { $0.episodeURL })
                        downloaded = localIDs
                        Task { await loadRealCover() }
                    }
                    .onChange(of: locateTick) { _ in
                        selectedSegment = 0
                        reversed = false
                        chapterFilter = ""
                        locateCurrent(proxy)
                    }
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "list.bullet").font(.system(size: 44)).foregroundColor(.secondary)
                    Text("当前音频没有目录").font(.subheadline).foregroundColor(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            // 底部固定迷你播放条（对齐官方整页目录）
            // 【v1.1.15】embedded(push) 时底层已有全局 MiniPlayer，关掉自带避免两层重叠；
            // fullScreenCover 时底层被盖住，保留自带这份。
            if !embedded && player.hasMiniTrack {
                MiniPlayerView()
                    .overlay(alignment: .top) { Divider() }
            }
        }
        // 【v1.1.19】对齐 5.8.1：共N集+准星/搜索/倒序已移入页内 Section，导航栏不再显示标题
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        // 【v1.1.15】embedded(push) 时隐藏插件 TabBar（底层 TabView 自带），只留宿主 tab；
        // fullScreenCover 时已是全屏，无需处理。
        .toolbar(embedded ? .hidden : .automatic, for: .tabBar)
        .toolbar {
            // 【v1.1.15】embedded(push) 时系统已有返回按钮，去掉自带 chevron 避免两个「<」重叠。
            if !embedded {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(systemName: "chevron.left") }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 16) {
                    // 已在书架：红心（点击可移出/重新加入书架）
                    Button {
                        guard let item else { return }
                        if library.items.contains(where: { $0.id == item.id }) {
                            library.remove(item)
                        } else {
                            library.addOrUpdate(sourceID: item.sourceID, book: item.book, episodes: item.episodes)
                        }
                    } label: {
                        Image(systemName: (item.map { library.containsTitle($0.book.title) } ?? false) ? "heart.fill" : "heart")
                            .foregroundColor((item.map { library.containsTitle($0.book.title) } ?? false) ? .red : .secondary)
                    }
                    // 更多菜单（对齐 5.8.1 详情页「...」）
                    Menu {
                        Label(menuStatusText, systemImage: "info.circle")
                        Divider()
                        Button { showBookSettings = true } label: { Label("本书设置 / 更换封面", systemImage: "gearshape") }
                        Button { Task { await refreshChapters() } } label: { Label("刷新章节", systemImage: "arrow.clockwise") }
                        Button { searchOtherSources() } label: { Label("搜索其它源", systemImage: "magnifyingglass") }
                        Button {
                            if let item {
                                dismiss()
                                NotificationCenter.default.post(name: .audiobookOpenBookmarks, object: item.id)
                            }
                        } label: { Label("书签", systemImage: "bookmark") }
                        Button { Task { await downloadAll() } } label: { Label("下载全部章节", systemImage: "square.and.arrow.down") }
                        Button { showRangeDownload = true } label: { Label("按区间下载...", systemImage: "arrow.down.circle") }
                        // 【v1.1.28】批量预缓存（对齐 5.8.1 PrecacheSheet）
                        Button { showPrecache = true } label: { Label("批量预缓存...", systemImage: "bolt.horizontal") }
                        // 【v1.1.28】章节规则（对齐 5.8.1 ChapterRuleSheet）
                        Button { showChapterRule = true } label: { Label("章节规则...", systemImage: "text.badge.star") }
                    } label: { Image(systemName: "ellipsis") }
                }
            }
        }
        .sheet(isPresented: $showBookSettings) {
            BookSettingsSheet(itemID: item?.id ?? "", bookTitle: item?.book.title ?? "", defaultCover: item?.book.coverUrl ?? "")
                .environmentObject(bookPrefs)
                .environmentObject(settings)
                .environmentObject(library)
        }
        .sheet(isPresented: $showRangeDownload) {
            NavigationStack {
                Form {
                    Section("下载区间（第 N 集 至 第 M 集）") {
                        TextField("起始集，如 1", text: $rangeFrom).keyboardType(.numberPad)
                        TextField("结束集，如 50", text: $rangeTo).keyboardType(.numberPad)
                    }
                    Section {
                        Button("开始下载") {
                            guard let item else { return }
                            let from = (Int(rangeFrom) ?? 1) - 1
                            let to = (Int(rangeTo) ?? item.episodes.count) - 1
                            showRangeDownload = false
                            Task { await downloadRange(item: item, from: max(0, from), to: min(item.episodes.count - 1, to)) }
                        }
                    }
                    if !batchStatus.isEmpty { Section { Text(batchStatus).font(.caption) } }
                }
                .navigationTitle("按区间下载")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { showRangeDownload = false } } }
            }
            .presentationDetents([.medium])
        }
        // 【v1.1.28】章节规则 Sheet（对齐 5.8.1 ChapterRuleSheet）
        .sheet(isPresented: $showChapterRule) {
            if let item {
                ChapterRuleSheet(itemID: item.id, bookTitle: item.book.title, episodes: item.episodes)
            }
        }
        // 【v1.1.28】批量预缓存 Sheet（对齐 5.8.1 PrecacheSheet）
        .sheet(isPresented: $showPrecache) {
            if let item {
                NavigationStack {
                    PrecacheSheet(item: item).environmentObject(registry)
                }
            }
        }
    }

    /// 章节行：无序号 + 进度 + 下载箭头 + 当前集波形高亮（对齐 5.8.1 整页目录）
    @ViewBuilder
    private func chapterRow(_ ep: SstsEpisode, item: LibraryItem) -> some View {
        let isCurrent = player.currentEpisodeURL == ep.url
        let progress = item.episodeProgress[ep.url] ?? 0
        let isFinished = item.finishedEpisodes.contains(ep.url) || item.isFinished
        HStack(spacing: 8) {
            Button {
                if isCurrent && player.isPlaying { player.pause() }
                else { Task { await play(ep, item: item) } }
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ep.title)
                            .font(.subheadline)
                            .foregroundColor(isCurrent ? .orange : .primary)
                            .lineLimit(1)
                        if isCurrent && player.duration > 0 && player.currentTime > 0 {
                            Text("听至 \(fmtClock(player.currentTime)) · \(Int(player.currentTime / player.duration * 100))%")
                                .font(.caption2).foregroundColor(.orange)
                        } else if isFinished && progress > 0 {
                            Text("已听完").font(.caption2).foregroundColor(.green)
                        } else if progress > 0 {
                            Text("已听 \(fmtClock(progress))").font(.caption2).foregroundColor(.secondary)
                        }
                    }
                    Spacer()
                    if isCurrent && player.isPlaying {
                        HStack(spacing: 2) {
                            ForEach(0..<3, id: \.self) { _ in Capsule().fill(Color.orange).frame(width: 2, height: 12) }
                        }.frame(width: 16)
                    }
                }
            }
            .buttonStyle(.plain)
            if downloaded.contains(ep.url) {
                // 【v1.1.27】已下载：橙色对勾（对齐 5.8.1 章节右侧标记）
                Image(systemName: "checkmark.circle.fill").foregroundColor(.orange).frame(width: 20)
            } else {
                Button { Task { await download(ep, item: item) } } label: {
                    Image(systemName: "arrow.down").foregroundColor(.secondary).frame(width: 20)
                }.buttonStyle(.plain)
            }
        }
        .padding(.vertical, 4)
        .listRowBackground(isCurrent ? Color.orange.opacity(0.12) : nil)
    }

    /// 【v1.1.19】信息行：作者 / 演播 / 状态
    @ViewBuilder
    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.caption2).foregroundColor(.secondary)
            Text(value.isEmpty ? "—" : value).font(.caption2).lineLimit(1)
        }
    }

    /// 继续播放：从本书最近播放记录续播（当前集属于本书时优先），没有记录则播第一集
    private func resumePlay(item: LibraryItem) async {
        let target = resumeTargetURL(item)
        let ep = item.episodes.first { $0.url == target } ?? item.episodes.first
        guard let ep, let source = registry.source(byID: item.sourceID) else { return }
        let info = await Task.detached { source.engine.audioInfo(source, episodeUrl: ep.url) }.value
        let resume = library.progress(for: item.id, episodeURL: ep.url)
        let p = bookPrefs.pref(for: item.id)
        let cover = p.coverOverride.isEmpty ? effectiveCover : p.coverOverride
        await MainActor.run {
            player.play(url: info.url, title: ep.title, headers: info.headers,
                        itemID: item.id, episodeURL: ep.url, resumeAt: resume, coverURL: cover)
            if p.speed > 0 { player.setRate(p.speed) }
        }
    }

    /// 【v1.1.19】后台补真实封面/演播：guoguo 系 bookDetail 不返回封面时用书名搜索兜底
    private func loadRealCover() async {
        guard let item, let source = registry.source(byID: item.sourceID) else { return }
        let detail = await Task.detached {
            source.engine.bookDetail(source, bookUrl: item.book.bookUrl, loadEpisodes: false)
        }.value
        var foundCover = detail.coverUrl
        let artist = detail.artist
        if foundCover.isEmpty && item.book.coverUrl.isEmpty {
            foundCover = await Task.detached {
                let res = source.engine.search(source, keywords: item.book.title, page: 1)
                if let exact = res.books.first(where: { $0.bookUrl == item.book.bookUrl }), !exact.coverUrl.isEmpty { return exact.coverUrl }
                return res.books.first(where: { !$0.coverUrl.isEmpty })?.coverUrl ?? ""
            }.value
        }
        let finalCover = foundCover
        await MainActor.run {
            if !artist.isEmpty { detailArtist = artist }
            if !finalCover.isEmpty {
                detailCoverUrl = finalCover
                library.updateCover(itemID: item.id, coverURL: finalCover)
            }
        }
    }

    /// 滚动到当前播放集（延迟等 List 布局完成）
    private func locateCurrent(_ proxy: ScrollViewProxy) {
        guard let url = player.currentEpisodeURL else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            withAnimation(nil) { proxy.scrollTo(url, anchor: .top) }
        }
    }

    private func fmtClock(_ t: TimeInterval) -> String {
        guard t.isFinite && t >= 0 else { return "0分0秒" }
        return "\(Int(t) / 60)分\(Int(t) % 60)秒"
    }

    private func download(_ ep: SstsEpisode, item: LibraryItem) async {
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

    private func play(_ ep: SstsEpisode, item: LibraryItem) async {
        guard let source = registry.source(byID: item.sourceID) else { return }
        let info = await Task.detached { source.engine.audioInfo(source, episodeUrl: ep.url) }.value
        let resume = library.progress(for: item.id, episodeURL: ep.url)
        let p = BookPrefsStore.shared.pref(for: item.id)
        let cover = p.coverOverride.isEmpty ? item.book.coverUrl : p.coverOverride
        await MainActor.run {
            player.play(url: info.url, title: ep.title, headers: info.headers,
                        itemID: item.id, episodeURL: ep.url, resumeAt: resume, coverURL: cover)
            if p.speed > 0 { player.setRate(p.speed) }
        }
    }

    /// 刷新章节：重新解析目录并覆盖（不丢进度）
    private func refreshChapters() async {
        guard let item, let source = registry.source(byID: item.sourceID) else { return }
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
        guard let item else { return }
        NotificationCenter.default.post(name: .audiobookOpenSearchWithKeyword, object: item.book.title)
    }

    private func downloadAll() async {
        guard let item, let source = registry.source(byID: item.sourceID), !item.episodes.isEmpty else { return }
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

    private func downloadRange(item: LibraryItem, from: Int, to: Int) async {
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
}
