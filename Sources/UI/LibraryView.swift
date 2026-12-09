import SwiftUI

/// 【v1.7.0】书架页：完整对齐官方 5.8.1 LibraryScreen
/// 顶部二级 tab：书架 / 最近播放 / 书签 / 已下载 + 刷新图标
/// 书架 tab：分类筛选（全部 / 各分类 / 新建分类）+ 官方书籍行
@MainActor
struct LibraryView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var registry: SourceRegistry
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var bookmarks: BookmarksStore

    private enum ShelfTab: Int, CaseIterable {
        case shelf = 0, recent, bookmarks, downloaded
        var title: String {
            switch self {
            case .shelf: return "书架"
            case .recent: return "最近播放"
            case .bookmarks: return "书签"
            case .downloaded: return "已下载"
            }
        }
    }
    @State private var tab: ShelfTab = .shelf
    @State private var path = NavigationPath()   // 【v1.1.12】半屏目录「详情页」跳转 push 对应书籍

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                // 官方顶部：二级 tab（无大标题，直接横排）+ 刷新图标
                HStack(spacing: 18) {
                    ForEach(ShelfTab.allCases, id: \.rawValue) { t in
                        Button { tab = t } label: {
                            Text(t.title)
                                .font(tab == t ? .title3.bold() : .title3)
                                .foregroundColor(tab == t ? .primary : .secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                    Button {
                        refreshProgress()
                    } label: {
                        Image(systemName: "arrow.clockwise").foregroundColor(.primary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal).padding(.top, 6).padding(.bottom, 10)

                switch tab {
                case .shelf:
                    ShelfTabView()
                case .recent:
                    RecentTabView()
                case .bookmarks:
                    BookmarksView()
                case .downloaded:
                    DownloadsView()
                }
            }
            .navigationBarHidden(true)
            // 【v1.1.23】恢复 v1.1.21 的详情页分流（用户明确要求"不要改分流"）：
            // 正在播的书 → FullChapterListView 整页目录；没在播的书 → BookDetailView。
            // 本次只把 BookDetailView 页面本身改成 5.8.1 整页样式，路由分流逻辑一律不动。
            .navigationDestination(for: LibraryItem.self) { item in
                BookDetailRouter(item: item, isPlaying: player.currentItemID == item.id)
            }
        }
        // 【v1.4.0】详情页「书签」：切到书签二级 tab
        .onReceive(NotificationCenter.default.publisher(for: .audiobookOpenBookmarks)) { _ in
            tab = .bookmarks
        }
        // 【v1.1.28】修复断链：宿主 openHistory() → 切到「最近播放」二级 tab（与 openBookmarks 对称）
        .onReceive(NotificationCenter.default.publisher(for: .audiobookOpenHistory)) { _ in
            tab = .recent
        }
        // 【v1.1.12】半屏目录「详情页」：切到书架 tab 并 push 对应书籍详情
        .onReceive(NotificationCenter.default.publisher(for: .audiobookOpenBookDetail)) { note in
            guard let id = note.object as? String,
                  let target = library.items.first(where: { $0.id == id }) else { return }
            tab = .shelf
            path = NavigationPath()   // 清掉旧栈，避免多次点击叠加详情
            path.append(target)
        }
    }

    private func refreshProgress() {
        // 触发一次 UI 刷新（进度数据本身由播放器实时写入）
        library.objectWillChange.send()
    }
}

/// 【v1.1.23】详情页分流路由（逐字恢复 v1.1.21，用户明确要求"不要改分流"）：
/// 正在播的书进整页目录 FullChapterListView；没在播的书进 BookDetailView。
/// 本版仅把 BookDetailView 页面本身改成 5.8.1 整页样式，分流判断保持不变。
private struct BookDetailRouter: View {
    let item: LibraryItem
    let isPlaying: Bool
    var body: some View {
        if isPlaying {
            FullChapterListView(focusItem: item, embedded: true)
        } else {
            BookDetailView(item: item).toolbar(.hidden, for: .tabBar)
        }
    }
}

/// 书架 tab：分类筛选 + 书籍列表（对齐官方分类管理与书籍行）
@MainActor
private struct ShelfTabView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var registry: SourceRegistry
    @State private var selectedCategory: String = ""   // ""=全部
    @State private var showNewCategory = false
    @State private var newCategoryName = ""
    @State private var moveItem: LibraryItem?
    @State private var renameCategory: String?

    private var categories: [(name: String, count: Int)] {
        [(name: "", count: library.items.count)] + library.categories.map { (name: $0, count: library.count(in: $0)) }
    }
    private var visibleItems: [LibraryItem] {
        if selectedCategory.isEmpty { return library.items }
        return library.items.filter { $0.category == selectedCategory }
    }

    var body: some View {
        VStack(spacing: 0) {
            // 分类筛选胶囊行（全部 + 各分类 + 新建分类）
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(categories, id: \.name) { cat in
                        Button {
                            selectedCategory = cat.name
                        } label: {
                            HStack(spacing: 4) {
                                Text(cat.name.isEmpty ? "全部" : cat.name)
                                Text("\(cat.count)").font(.caption2).opacity(0.8)
                            }
                            .padding(.horizontal, 14).padding(.vertical, 7)
                            // 【v1.1.7】对齐官方：选中=橙描边浅底橙字，未选中=灰底
                            .background(selectedCategory == cat.name ? Color.orange.opacity(0.12) : Color(.secondarySystemBackground))
                            .foregroundColor(selectedCategory == cat.name ? .orange : .primary)
                            .overlay(
                                Capsule().stroke(Color.orange, lineWidth: selectedCategory == cat.name ? 1.5 : 0)
                            )
                            .cornerRadius(16)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            if !cat.name.isEmpty {
                                Button { renameCategory = cat.name } label: { Label("重命名分类", systemImage: "pencil") }
                                Button(role: .destructive) { library.deleteCategory(cat.name) } label: { Label("删除分类", systemImage: "trash") }
                            }
                        }
                    }
                    Button { showNewCategory = true } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "plus")
                            Text("新建分类")
                        }
                        .padding(.horizontal, 14).padding(.vertical, 7)
                        // 【v1.1.7】对齐官方：描边胶囊
                        .background(Color(.secondarySystemBackground))
                        .foregroundColor(.primary)
                        .overlay(Capsule().stroke(Color.secondary.opacity(0.4), lineWidth: 1))
                        .cornerRadius(16)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal)
            }
            .padding(.bottom, 8)

            if visibleItems.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "books.vertical").font(.system(size: 48)).foregroundColor(.secondary)
                    Text(selectedCategory.isEmpty ? "书架是空的" : "这个分类里还没有书")
                        .font(.headline)
                    Text("去「发现」页搜索书籍并加入书架")
                        .font(.caption).foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // 【v1.1.16】对齐 5.8.1：书籍行右侧只有橙色播放按钮，无系统 disclosure「>」箭头。
                // 用 ScrollView+LazyVStack 代替 List（chevron 是 List 自动加的）；长按菜单保留移除/移动。
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(visibleItems) { item in
                            // 【v1.1.28】NavigationLink 移入 LibraryRow 内部，只包「封面+文字」，
                            // 播放键独立于导航之外，避免点播放键误进详情。
                            LibraryRow(item: item)
                            .contextMenu {
                                Button { moveItem = item } label: { Label("移动到分类", systemImage: "folder") }
                                Button(role: .destructive) { library.remove(item) } label: { Label("从书架移除", systemImage: "trash") }
                            }
                            Divider().padding(.leading, 76)
                        }
                    }
                }
            }
        }
        .alert("新建分类", isPresented: $showNewCategory) {
            TextField("分类名", text: $newCategoryName)
            Button("取消", role: .cancel) { newCategoryName = "" }
            Button("确定") {
                let n = newCategoryName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !n.isEmpty {
                    library.addCategory(n)
                    selectedCategory = n
                }
                newCategoryName = ""
            }
        } message: {
            Text("输入分类名称。新建后可在书籍上长按「移动到分类」把书放进来。")
        }
        .actionSheet(item: $moveItem) { item in
            ActionSheet(title: Text("移动到分类"), buttons:
                [.default(Text("未分类")) { library.move(item, to: "") }] +
                library.categories.map { c in .default(Text(c)) { library.move(item, to: c) } } +
                [.cancel(Text("取消"))])
        }
        .alert("重命名分类", isPresented: Binding(
            get: { renameCategory != nil },
            set: { if !$0 { renameCategory = nil } }
        )) {
            TextField("新分类名", text: $newCategoryName)
            Button("取消", role: .cancel) { newCategoryName = ""; renameCategory = nil }
            Button("确定") {
                if let old = renameCategory { library.renameCategory(old, to: newCategoryName) }
                if selectedCategory == renameCategory { selectedCategory = newCategoryName.trimmingCharacters(in: .whitespacesAndNewlines) }
                newCategoryName = ""; renameCategory = nil
            }
        } message: {
            Text("该分类下所有书籍会一起改名。")
        }
    }
}

/// 最近播放 tab（对齐官方"最近播放"二级 tab）
@MainActor
private struct RecentTabView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayerManager

    var body: some View {
        Group {
            if library.recentlyPlayed.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "clock.arrow.circlepath").font(.system(size: 48)).foregroundColor(.secondary)
                    Text("最近播放记录").font(.headline)
                    Text("听过的书会按时间排在这里").font(.caption).foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // 【v1.1.16】同样去掉右侧 disclosure 箭头，对齐书架页
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(library.recentlyPlayed) { item in
                            // 【v1.1.28】同书架页：NavigationLink 只包信息区，播放键独立
                            LibraryRow(item: item)
                            Divider().padding(.leading, 76)
                        }
                    }
                }
            }
        }
    }
}

/// 官方书籍行：封面 + 标题 + 播者·源 + 橙红集数进度 + 右侧播放按钮
struct LibraryRow: View {
    let item: LibraryItem
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var registry: SourceRegistry
    @EnvironmentObject private var player: AudioPlayerManager

    private var sourceName: String { registry.source(byID: item.sourceID)?.name ?? item.sourceID }

    /// 【v1.1.10】当前续播集：优先 lastPlayedEpisodeURL（真正在播的那一集），
    /// 兜底取「最后一个」有进度的集。修复「播到第360集，书架仍显示第1集」——
    /// 旧逻辑用 firstIndex 永远命中第1集（第一次播放留下的进度），导致进度条不动。
    private var resumeIndex: Int? {
        let last = item.lastPlayedEpisodeURL
        if !last.isEmpty, let idx = item.episodes.firstIndex(where: { $0.url == last }) {
            return idx
        }
        return item.episodes.lastIndex { (item.episodeProgress[$0.url] ?? 0) > 0 }
    }

    /// 官方进度文案：第70/709集 · 09:04
    private var progressText: String {
        let idx = (resumeIndex ?? 0) + 1
        let url = item.episodes[safe: resumeIndex ?? 0]?.url ?? item.lastPlayedEpisodeURL
        let secs = item.episodeProgress[url] ?? 0
        let m = Int(secs) / 60, s = Int(secs) % 60
        let time = String(format: "%02d:%02d", m, s)
        return "第\(idx)/\(item.episodes.count)集 · \(time)"
    }

    var body: some View {
        HStack(spacing: 12) {
            // 【v1.1.28】NavigationLink 只包封面+文字信息区；右侧播放键独立，
            // 点击播放键不再被外层导航捕获（真机点播放键不会误进详情页）。
            NavigationLink(value: item) {
                HStack(spacing: 12) {
                    CoverImage(url: item.book.coverUrl, sourceID: item.sourceID, fallbackTitle: item.book.title)
                        .frame(width: 56, height: 76).clipped().cornerRadius(6)

                    VStack(alignment: .leading, spacing: 5) {
                        Text(item.book.title).font(.subheadline.weight(.semibold)).lineLimit(1)

                        // 官方：作者/播者 · 来源
                        let presenter = item.book.artist.isEmpty ? item.book.author : item.book.artist
                        if !presenter.isEmpty || !sourceName.isEmpty {
                            Text([presenter, sourceName].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.caption).foregroundColor(.secondary).lineLimit(1)
                        }

                        // 官方：橙红集数进度（仅播放过才显示）
                        if !item.episodes.isEmpty && (item.episodeProgress.values.contains { $0 > 0 }) {
                            Text(progressText + (item.isFinished ? " · 已完成" : ""))
                                .font(.caption.weight(.medium)).foregroundColor(.orange).lineLimit(1)
                        } else if !item.book.status.isEmpty {
                            Text(item.book.status).font(.caption2).foregroundColor(.secondary).lineLimit(1)
                        }
                    }
                }
            }
            .buttonStyle(.plain)

            Spacer(minLength: 4)

            // 官方：右侧橙色播放按钮（断点续播）——【v1.1.10】从当前集续播，不再跳回第1集
            if let ep = item.episodes[safe: resumeIndex ?? 0] ?? item.episodes.first {
                Button {
                    Task { await play(ep, item: item) }
                } label: {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 30)).foregroundColor(.orange)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 6)
    }

    private func play(_ ep: SstsEpisode, item: LibraryItem) async {
        guard let source = registry.source(byID: item.sourceID) else { return }
        let info = await Task.detached { source.engine.audioInfo(source, episodeUrl: ep.url) }.value
        let resume = library.progress(for: item.id, episodeURL: ep.url)
        await MainActor.run {
            player.play(url: info.url, title: ep.title, headers: info.headers,
                        itemID: item.id, episodeURL: ep.url, resumeAt: resume,
                        coverURL: item.book.coverUrl)
        }
    }
}

// 安全数组下标
private extension Array {
    subscript(safe index: Int) -> Element? {
        get { indices.contains(index) ? self[index] : nil }
    }
}
