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
    @State private var rangeFrom = ""
    @State private var rangeTo = ""
    @State private var batchStatus = ""

    private var item: LibraryItem? { focusItem ?? library.items.first { $0.id == player.currentItemID } }

    /// 定位到当前播放集在完整目录里的序号（1-based）
    private var currentIndex: Int {
        guard let item, let url = player.currentEpisodeURL else { return 0 }
        return (item.episodes.firstIndex { $0.url == url } ?? -1) + 1
    }

    /// 官方分段标签：全部 / 1-50 / 51-100 …
    private var segments: [(label: String, range: ClosedRange<Int>?)] {
        guard let eps = item?.episodes, !eps.isEmpty else { return [] }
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
        guard let eps = item?.episodes else { return [] }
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
                    .onAppear { locateCurrent(proxy) }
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
            if !embedded && !player.currentURL.isEmpty {
                MiniPlayerView()
                    .overlay(alignment: .top) { Divider() }
            }
        }
        .navigationTitle(item.map { "共 \($0.episodes.count) 集" } ?? "目录")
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
                    // 定位到当前播放集（准星）
                    Button { locateTick += 1 } label: { Image(systemName: "scope") }
                    Button { showSearch.toggle() } label: { Image(systemName: "magnifyingglass") }
                    Button { reversed.toggle() } label: { Image(systemName: "arrow.up.arrow.down") }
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
                        Label("状态：\(item?.statusText ?? "") · \(item?.episodes.count ?? 0) 集", systemImage: "info.circle")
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
                Image(systemName: "arrow.down.circle.fill").foregroundColor(.green).frame(width: 20)
            } else {
                Button { Task { await download(ep, item: item) } } label: {
                    Image(systemName: "arrow.down").foregroundColor(.secondary).frame(width: 20)
                }.buttonStyle(.plain)
            }
        }
        .padding(.vertical, 4)
        .listRowBackground(isCurrent ? Color.orange.opacity(0.12) : nil)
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
