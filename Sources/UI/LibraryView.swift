import SwiftUI

/// 书架：收藏的书 + 最近播放 + 进度（对齐 ssts）
struct LibraryView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var registry: SourceRegistry
    @EnvironmentObject private var player: AudioPlayerManager

    var body: some View {
        NavigationStack {
            Group {
                if library.items.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "books.vertical").font(.system(size: 48)).foregroundColor(.secondary)
                        Text("书架是空的").font(.headline)
                        Text("去「发现」页搜索书籍并加入书架").font(.caption).foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(library.items) { item in
                            NavigationLink(value: item) {
                                LibraryRow(item: item)
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) { library.remove(item) } label: {
                                    Label("移除", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("书架")
            .navigationDestination(for: LibraryItem.self) { item in
                BookDetailView(item: item)
            }
        }
    }
}

struct LibraryRow: View {
    let item: LibraryItem
    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        HStack(spacing: 12) {
            AsyncImage(url: URL(string: item.book.coverUrl)) { phase in
                switch phase {
                case .success(let img): img.resizable().scaledToFill()
                default: Color.orange.opacity(0.15).overlay(Image(systemName: "book.fill").foregroundColor(.orange))
                }
            }
            .frame(width: 52, height: 70).clipped().cornerRadius(6)

            VStack(alignment: .leading, spacing: 4) {
                Text(item.book.title).font(.headline).lineLimit(1)
                Text(item.book.author.isEmpty ? item.sourceID : item.book.author)
                    .font(.caption).foregroundColor(.secondary)
                let played = item.episodes.filter { (item.episodeProgress[$0.url] ?? 0) > 0 }.count
                Text("已听 \(played)/\(item.episodes.count) 集" + (item.isFinished ? " · 已完成" : ""))
                    .font(.caption2).foregroundColor(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}
