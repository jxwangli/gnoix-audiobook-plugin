import SwiftUI

/// 已下载记录按书聚合的分组（对齐 5.8.1 Downloads：一本书一张卡片）。
private struct DownloadBookGroup: Identifiable {
    let sourceID: String
    let bookTitle: String
    let recs: [DownloadedChapter]
    var id: String { "\(sourceID)||\(bookTitle)" }
    var totalBytes: Int64 { recs.reduce(0) { $0 + $1.sizeBytes } }
}

private func fmtDownloadSize(_ b: Int64) -> String {
    if b > 1024 * 1024 { return String(format: "%.1f MB", Double(b) / 1024 / 1024) }
    return String(format: "%.0f KB", Double(b))
}

/// 【v1.1.26】已下载：对齐 5.8.1 Downloads —— 按「书」聚合成卡片
/// （封面 / 书名 / 来源 / 已下载 N 集 · 大小 · 共 M 集 / 右侧垃圾桶删整本），
/// 顶部统计行「共占用 X MB · 卸载应用时会一起删除」+「暂停全部」。
/// 点书卡片进入该书已下载章节列表（保留单集播放/删除）。
/// 说明：本插件下载为串行即时落盘，无持久下载队列，故不虚报「正在下载 N 集」，
/// 只展示真实数据（已下载集数 / 大小 / 书架总集数）。
struct DownloadsView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var registry: SourceRegistry
    @ObservedObject private var downloads = DownloadStore.shared

    private var groups: [DownloadBookGroup] {
        var map: [String: [DownloadedChapter]] = [:]
        var order: [String] = []
        for r in downloads.items {
            let key = "\(r.sourceID)||\(r.bookTitle)"
            if map[key] == nil { order.append(key) }
            map[key, default: []].append(r)
        }
        return order.compactMap { key in
            guard let arr = map[key], let first = arr.first else { return nil }
            return DownloadBookGroup(sourceID: first.sourceID, bookTitle: first.bookTitle, recs: arr)
        }
    }

    private var totalBytes: Int64 { downloads.items.reduce(0) { $0 + $1.sizeBytes } }

    var body: some View {
        Group {
            if downloads.items.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "square.and.arrow.down")
                        .font(.system(size: 48)).foregroundColor(.secondary)
                    Text("还没有下载").font(.headline)
                    Text("在书的详情页点章节右边的下载按钮，或者在右上角菜单里选\"下载全部章节\"。下载好的章节没有网络也能听。")
                        .font(.caption).foregroundColor(.secondary).multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    // 统计行（对齐 5.8.1：共占用 · 卸载应用时会一起删除 + 暂停全部）
                    Section {
                        HStack(spacing: 8) {
                            Text("共占用 \(fmtDownloadSize(totalBytes)) · 卸载应用时会一起删除")
                                .font(.caption).foregroundColor(.secondary)
                            Spacer(minLength: 4)
                            Button { downloads.isPaused.toggle() } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: downloads.isPaused ? "play.fill" : "pause.fill")
                                    Text(downloads.isPaused ? "继续全部" : "暂停全部")
                                }
                                .font(.caption.bold()).foregroundColor(.orange)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    // 书籍卡片（按书聚合）
                    Section {
                        ForEach(groups) { g in
                            ZStack {
                                // 隐形 NavigationLink 铺满整行承载跳转，隐藏系统箭头，外观对齐 5.8.1 卡片
                                NavigationLink(destination: BookDownloadsView(group: g)) {
                                    EmptyView()
                                }
                                .opacity(0)
                                HStack(spacing: 6) {
                                    bookCard(g)
                                    Spacer(minLength: 0)
                                    Button { removeBook(g) } label: {
                                        Image(systemName: "trash").foregroundColor(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
            }
        }
        // 不再自带 NavigationStack / navigationTitle：本视图嵌在 LibraryView 的 tab 里，
        // 顶部「书架/最近播放/书签/已下载」tab 行由 LibraryView 提供（对齐 5.8.1 单标题栏）。
    }

    private func bookCard(_ g: DownloadBookGroup) -> some View {
        HStack(spacing: 12) {
            CoverImage(url: coverURL(for: g), sourceID: g.sourceID, fallbackTitle: g.bookTitle)
                .frame(width: 54, height: 74).clipped().cornerRadius(5)
            VStack(alignment: .leading, spacing: 6) {
                Text(g.bookTitle).font(.subheadline.bold()).lineLimit(2)
                Text(sourceName(g.sourceID)).font(.caption).foregroundColor(.secondary)
                HStack(spacing: 3) {
                    Text("已下载 \(g.recs.count) 集 · \(fmtDownloadSize(g.totalBytes))")
                    let total = totalEpisodes(for: g)
                    if total > 0 { Text("· 共 \(total) 集") }
                }
                .font(.caption2).foregroundColor(.orange).lineLimit(1)
            }
        }
    }

    private func coverURL(for g: DownloadBookGroup) -> String {
        library.items.first { $0.sourceID == g.sourceID && $0.book.title == g.bookTitle }?.book.coverUrl ?? ""
    }
    private func sourceName(_ id: String) -> String {
        registry.source(byID: id)?.name ?? id
    }
    private func totalEpisodes(for g: DownloadBookGroup) -> Int {
        library.items.first { $0.sourceID == g.sourceID && $0.book.title == g.bookTitle }?.episodes.count ?? 0
    }
    private func removeBook(_ g: DownloadBookGroup) {
        let files = downloads.removeBook(sourceID: g.sourceID, bookTitle: g.bookTitle)
        for f in files { AudioFileCache.shared.removeCachedFile(fileName: f) }
    }
}

/// 某本书的已下载章节列表（点书卡片进入）
private struct BookDownloadsView: View {
    let group: DownloadBookGroup
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var downloads = DownloadStore.shared

    var body: some View {
        List {
            Section {
                HStack {
                    Text("已下载 \(group.recs.count) 集").font(.subheadline.bold())
                    Spacer()
                    Text(fmtDownloadSize(group.totalBytes)).foregroundColor(.secondary)
                }
            }
            Section("已下载章节") {
                ForEach(group.recs) { rec in
                    HStack(spacing: 10) {
                        Image(systemName: "music.note").foregroundColor(.orange)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(rec.title).font(.subheadline).lineLimit(1)
                            Text("\(fmtDownloadSize(rec.sizeBytes)) · \(rec.addedAt, style: .date)")
                                .font(.caption2).foregroundColor(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Button {
                            if let local = downloads.localURL(for: rec,
                                                              cacheDirectory: AudioFileCache.shared.cacheDirectoryURL) {
                                player.playLocalFile(local, title: rec.title)
                                player.isPlayerExpanded = true
                            }
                        } label: {
                            Image(systemName: "play.circle").foregroundColor(.orange)
                        }
                        .buttonStyle(.plain)
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) { remove(rec) } label: {
                            Label("删除", systemImage: "trash")
                        }
                    }
                }
            }
        }
        .navigationTitle(group.bookTitle)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func remove(_ rec: DownloadedChapter) {
        AudioFileCache.shared.removeCachedFile(fileName: rec.fileName)
        downloads.remove(episodeURL: rec.episodeURL)
    }
}
