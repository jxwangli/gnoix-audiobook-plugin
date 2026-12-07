import SwiftUI

/// 发现：分类浏览（搜索已拆到独立的 SearchView，对齐 5.8.1 的 DiscoverScreen/SearchScreen 分离）
struct DiscoverView: View {
    var body: some View {
        NavigationStack {
            CategoryBrowserView()
                .navigationTitle("发现")
        }
    }
}

struct BookRoute: Hashable {
    let sourceID: String
    let book: SstsBook
}

/// 搜索/分类结果中共用的书籍行
struct BookRow: View {
    let book: SstsBook
    let sourceName: String
    var body: some View {
        HStack(spacing: 10) {
            AsyncImage(url: URL(string: book.coverUrl)) { phase in
                switch phase {
                case .success(let img): img.resizable().scaledToFill()
                default: Color.gray.opacity(0.15).overlay(Image(systemName: "book"))
                }
            }
            .frame(width: 44, height: 60).clipped().cornerRadius(4)
            VStack(alignment: .leading, spacing: 3) {
                Text(book.title).font(.subheadline).lineLimit(1)
                Text(book.author.isEmpty ? sourceName : book.author).font(.caption).foregroundColor(.secondary)
                if !book.intro.isEmpty { Text(book.intro).font(.caption2).foregroundColor(.secondary).lineLimit(1) }
            }
        }
    }
}
