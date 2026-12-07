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
    var sourceID: String = ""
    var body: some View {
        HStack(spacing: 10) {
            CoverImage(url: book.coverUrl, sourceID: sourceID, fallbackTitle: book.title)
                .frame(width: 44, height: 60).clipped().cornerRadius(4)
            VStack(alignment: .leading, spacing: 3) {
                Text(book.title).font(.subheadline).lineLimit(1)
                // 【v1.7.0】官方：作者·播者（图4"青鸾峰上·有声的紫襟"）
                let presenter = [book.author, book.artist].filter { !$0.isEmpty }.joined(separator: "·")
                Text(presenter.isEmpty ? sourceName : presenter)
                    .font(.caption).foregroundColor(.secondary).lineLimit(1)
                // 【v1.7.0】官方状态：全集完结 / 更新至250集
                if !book.status.isEmpty {
                    Text(book.status).font(.caption2).foregroundColor(.secondary).lineLimit(1)
                }
            }
        }
    }
}
