import SwiftUI

/// 发现：分类浏览 + 聚合搜索（对齐 ssts）
struct DiscoverView: View {
    @EnvironmentObject private var registry: SourceRegistry
    @State private var query = ""
    @State private var searchResults: [(source: SstsSource, result: SstsSearchResult)] = []
    @State private var searching = false
    @State private var searchPerformed = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundColor(.secondary)
                    TextField("聚合搜索（多源同时搜）", text: $query)
                        .textFieldStyle(.plain)
                        .onSubmit { performSearch() }
                    if !query.isEmpty { Button("清除") { query = ""; searchResults = [] } }
                }
                .padding(12)
                .background(Color(.secondarySystemBackground))

                if searching {
                    ProgressView("正在搜索多个源…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if searchPerformed {
                    if searchResults.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "magnifyingglass").font(.system(size: 44)).foregroundColor(.secondary)
                            Text("没有找到“\(query)”相关结果").font(.subheadline).foregroundColor(.secondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        SearchResultsView(results: searchResults)
                    }
                } else {
                    CategoryBrowserView()
                }
            }
            .navigationTitle("发现")
        }
    }

    private func performSearch() {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        let kw = query
        searching = true
        searchPerformed = true
        searchResults = []

        // 硬超时兜底：即使某个源极端卡住（网络不可达），12 秒后也必须结束转圈，
        // 让用户至少能看到已经搜到的结果，而不是永远"正在搜索多个源…"。
        let token = SearchToken()
        currentSearchToken = token
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            guard self.currentSearchToken === token, self.searching else { return }
            self.searching = false
        }

        Task { @MainActor in
            await registry.aggregateSearch(keywords: kw) { source, result in
                if !self.searchResults.contains(where: { $0.source.id == source.id }) {
                    self.searchResults.append((source, result))
                }
                // 首个结果到达就结束转圈，用户立即看到数据；其余源在后台继续补充。
                self.searching = false
            } onFinish: {
                self.searching = false
            }
        }
    }

    /// 用于取消上一次搜索的超时保护（值类型占位，靠引用身份判断是否为当前搜索）。
    private final class SearchToken {}
    @State private var currentSearchToken: SearchToken? = nil
}

struct SearchResultsView: View {
    let results: [(source: SstsSource, result: SstsSearchResult)]
    @EnvironmentObject private var registry: SourceRegistry

    var body: some View {
        List {
            ForEach(results, id: \.source.id) { group in
                Section {
                    ForEach(group.result.books) { book in
                        NavigationLink(value: BookRoute(sourceID: group.source.id, book: book)) {
                            BookRow(book: book, sourceName: group.source.name)
                        }
                    }
                } header: {
                    HStack {
                        Text(group.source.name)
                        Spacer()
                        Text("\(group.result.books.count) 本").font(.caption2).foregroundColor(.secondary)
                    }
                }
            }
        }
        .navigationDestination(for: BookRoute.self) { route in
            SourceBookDetailView(sourceID: route.sourceID, book: route.book)
        }
    }
}

struct BookRoute: Hashable {
    let sourceID: String
    let book: SstsBook
}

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
