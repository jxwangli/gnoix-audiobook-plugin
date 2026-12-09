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
        // 【v1.1.10】打开详情页自动定位到当前/上次播放集（如第360集），
        // 并按需扩容分批显示，避免当前集落在未加载的 120 集之后。
        ScrollViewReader { proxy in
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
                    let isCurrent = player.currentEpisodeURL == ep.url
                    let progress = item.episodeProgress[ep.url] ?? 0
                    HStack(spacing: 8) {
                        Button {
                            Task { await playEpisode(ep) }
                        } label: {
                            HStack(spacing: 8) {
                                if isCurrent && player.isPlaying {
                                    HStack(spacing: 2) {
                                        ForEach(0..<3, id: \.self) { _ in Capsule().fill(Color.orange).frame(width: 2, height: 10) }
                                    }.frame(width: 16)
                                } else {
                                    Image(systemName: isCurrent ? "play.circle.fill" : "play.circle")
                                        .foregroundColor(.orange).frame(width: 16)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(idx + 1). \(ep.title)")
                                        .font(.subheadline)
                                        .foregroundColor(isCurrent ? .orange : .primary)
                                        .lineLimit(1)
                                    if isCurrent && player.duration > 0 && player.currentTime > 0 {
                                        Text("听至 \(fmtClock(player.currentTime)) · \(Int(player.currentTime / player.duration * 100))%")
                                            .font(.caption2).foregroundColor(.orange)
                                    } else if item.isFinished && progress > 0 {
                                        Text("已听完").font(.caption2).foregroundColor(.green)
                                    } else if progress > 0 {
                                        Text("已听 \(fmtClock(progress))").font(.caption2).foregroundColor(.secondary)
                                    }
                                }
                                Spacer()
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
                    .listRowBackground(isCurrent ? Color.orange.opacity(0.10) : nil)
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
        .onAppear { scrollToCurrentEpisode(proxy) }
        } // ScrollViewReader
        .navigationTitle(item.book.title)
        .navigationBarTitleDisplayMode(.inline)
        // 【v1.1.17】对齐 5.8.1：详情页底部显示宿主全局 TabBar（音乐/小说/听书/红果/设置）。
        // RootView 为第一界面隐藏了宿主 TabBar，这里在详情页单独恢复（第一界面仍只留插件一行）。
        .toolbar(.visible, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Label("状态：\(item.statusText) · \(item.episodes.count) 集", systemImage: "info.circle")
                    Divider()
                    Button { showBookSettings = true } label: { Label("更换封面", systemImage: "photo") }
                    Button { Task { await refreshChapters() } } label: { Label("刷新章节", systemImage: "arrow.clockwise") }
                    Button { searchOtherSources() } label: { Label("搜索其它源", systemImage: "magnifyingglass") }
                    Button { NotificationCenter.default.post(name: .audiobookOpenBookmarks, object: item.id) } label: {
                        Label("书签", systemImage: "bookmark")
                    }
                    Button { Task { await downloadAll() } } label: { Label("下载全部章节", systemImage: "square.and.arrow.down") }
                    Button { showRangeDownload = true } label: { Label("按区间下载...", systemImage: "arrow.down.circle") }
                } label: { Image(systemName: "ellipsis") }
            }
        }
        .task { await loadRealCover() }
        .sheet(isPresented: $showBookSettings) {
            BookSettingsSheet(itemID: item.id, bookTitle: item.book.title, defaultCover: item.book.coverUrl)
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
                            let from = (Int(rangeFrom) ?? 1) - 1
                            let to = (Int(rangeTo) ?? item.episodes.count) - 1
                            showRangeDownload = false
                            Task { await downloadRange(from: max(0, from), to: min(item.episodes.count - 1, to)) }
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
