import SwiftUI

/// 【v1.5.0】独立书签页：对齐 5.8.1 BookmarksTab。
/// 按书分组展示所有书签，点击跳转（打开对应书并定位到分集），可编辑备注、删除、清空。
struct BookmarksView: View {
    @EnvironmentObject private var bookmarks: BookmarksStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var registry: SourceRegistry
    @State private var editing: Bookmark?

    private var grouped: [(title: String, items: [Bookmark])] {
        let all = bookmarks.items
        var order: [String] = []
        var map: [String: [Bookmark]] = [:]
        for b in all {
            let key = b.bookTitle.isEmpty ? "未命名" : b.bookTitle
            if map[key] == nil { order.append(key) }
            map[key, default: []].append(b)
        }
        return order.map { (title: $0, items: map[$0] ?? []) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if bookmarks.items.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "bookmark").font(.system(size: 48)).foregroundColor(.secondary)
                        Text("还没有书签").font(.headline)
                        Text("听书时在播放页点「记书签」，即可记下当前位置")
                            .font(.caption).foregroundColor(.secondary).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(grouped, id: \.title) { group in
                            Section(group.title) {
                                ForEach(group.items) { bm in
                                    BookmarkRow(bookmark: bm) {
                                        jump(to: bm)
                                    }
                                    .swipeActions(edge: .trailing) {
                                        Button(role: .destructive) { bookmarks.remove(bm) } label: {
                                            Label("删除", systemImage: "trash")
                                        }
                                    }
                                    .contextMenu {
                                        Button { editing = bm } label: {
                                            Label("编辑备注", systemImage: "pencil")
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("书签")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("清空") { bookmarks.clearAll() }.disabled(bookmarks.items.isEmpty)
                }
            }
            .sheet(item: $editing) { bm in
                BookmarkEditSheet(bookmark: bm) { newNote in
                    bookmarks.update(bm, note: newNote)
                }
            }
        }
    }

    /// 书签跳转：优先用当前已播放的同 URL 直接 seek；否则找到书架条目重新加载音频。
    private func jump(to bm: Bookmark) {
        if player.currentEpisodeURL == bm.episodeURL && !player.currentURL.isEmpty {
            Task { await player.seek(to: bm.seconds) }
            player.isPlayerExpanded = true
            return
        }
        guard let item = library.items.first(where: { $0.id == bm.bookID }),
              let source = registry.source(byID: item.sourceID) else { return }
        let ep = item.episodes.first { $0.url == bm.episodeURL }
        let cover = item.book.coverUrl
        let itemID = item.id
        Task {
            let info = await Task.detached {
                source.engine.audioInfo(source, episodeUrl: bm.episodeURL)
            }.value
            await MainActor.run {
                player.play(url: info.url, title: ep?.title ?? bm.episodeTitle,
                            headers: info.headers, itemID: itemID,
                            episodeURL: bm.episodeURL, resumeAt: bm.seconds,
                            coverURL: cover)
                player.isPlayerExpanded = true
            }
        }
    }
}

private struct BookmarkRow: View {
    let bookmark: Bookmark
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(bookmark.episodeTitle.isEmpty ? "分集" : bookmark.episodeTitle)
                        .font(.subheadline).lineLimit(1)
                    Spacer()
                    Text(fmt(bookmark.seconds)).font(.caption).monospacedDigit().foregroundColor(.orange)
                }
                if !bookmark.note.isEmpty {
                    Text(bookmark.note).font(.caption2).foregroundColor(.secondary).lineLimit(2)
                }
                Text(bookmark.createdAt, style: .relative).font(.caption2).foregroundColor(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
    private func fmt(_ t: TimeInterval) -> String {
        String(format: "%d:%02d", Int(t) / 60, Int(t) % 60)
    }
}

private struct BookmarkEditSheet: View {
    let bookmark: Bookmark
    let onSave: (String) -> Void
    @State private var note: String
    @Environment(\.dismiss) private var dismiss

    init(bookmark: Bookmark, onSave: @escaping (String) -> Void) {
        self.bookmark = bookmark
        self.onSave = onSave
        _note = State(initialValue: bookmark.note)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("备注") {
                    TextField("写点什么，方便以后找到这里", text: $note, axis: .vertical)
                        .lineLimit(3...6)
                }
                Section {
                    Text("位置：\(bookmark.episodeTitle) · \(Int(bookmark.seconds)) 秒")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            .navigationTitle("编辑书签")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { onSave(note); dismiss() }
                }
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
        }
        .presentationDetents([.medium])
    }
}
