import SwiftUI

/// 【v1.4.0】独立搜索页：对齐 5.8.1 SearchScreen。
/// 搜索框 + 搜索历史（可清空）+ 按源分组的聚合结果。
struct SearchView: View {
    @EnvironmentObject private var registry: SourceRegistry
    @EnvironmentObject private var settings: AppSettingsStore
    @State private var query = ""
    @State private var results: [(source: SstsSource, result: SstsSearchResult)] = []
    @State private var searching = false
    @State private var searched = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // 搜索框
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundColor(.secondary)
                    TextField("搜索书名、作者、演播", text: $query)
                        .textFieldStyle(.plain)
                        .onSubmit { performSearch() }
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundColor(.secondary) }
                    }
                }
                .padding(10)
                .background(Color(.secondarySystemBackground))
                .cornerRadius(10)
                .padding(.horizontal).padding(.top, 8)

                if searching {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("正在搜索 \(registry.searchableSources.count) 个源…")
                            .font(.caption).foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if searched {
                    if results.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "magnifyingglass").font(.system(size: 44)).foregroundColor(.secondary)
                            Text("没有找到“\(query)”相关结果").font(.subheadline).foregroundColor(.secondary)
                            Text("可尝试其他关键词，或到「插件」页检查书源是否启用")
                                .font(.caption2).foregroundColor(.secondary).multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ResultsList(results: results)
                    }
                } else {
                    SearchHistoryView(query: $query, onSelect: { performSearch(keyword: $0) })
                }
            }
            .navigationTitle("搜索")
        }
    }

    private func performSearch(keyword: String? = nil) {
        let kw = (keyword ?? query).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty else { return }
        query = kw
        settings.addHistory(kw)
        searching = true
        searched = true
        results = []

        // 超时兜底：即使某源卡住网络，到点也必须停转圈
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(settings.searchTimeout) * 1_000_000_000)
            searching = false
        }

        Task { @MainActor in
            await registry.aggregateSearch(keywords: kw) { source, result in
                if !self.results.contains(where: { $0.source.id == source.id }) {
                    self.results.append((source, result))
                }
                self.searching = false  // 首结果即停转圈
            } onFinish: {
                self.searching = false
            }
        }
    }
}

/// 搜索历史（对齐 5.8.1 的 searchHistory）
private struct SearchHistoryView: View {
    @Binding var query: String
    @EnvironmentObject private var settings: AppSettingsStore
    let onSelect: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if settings.searchHistory.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "clock").font(.system(size: 40)).foregroundColor(.secondary.opacity(0.6))
                    Text("输入关键词开始搜索").font(.subheadline).foregroundColor(.secondary)
                    Text("同时搜索所有已启用的听书源").font(.caption2).foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack {
                    Text("搜索历史").font(.headline)
                    Spacer()
                    Button("清空") { settings.clearHistory() }.font(.caption).foregroundColor(.secondary)
                }
                .padding(.horizontal)

                ScrollView {
                    lazy var columns = [GridItem(.flexible()), GridItem(.flexible())]
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(settings.searchHistory, id: \.self) { keyword in
                            HStack {
                                Image(systemName: "clock.arrow.circlepath").font(.caption).foregroundColor(.secondary)
                                Text(keyword).font(.subheadline).lineLimit(1)
                                Spacer()
                            }
                            .padding(.horizontal, 10).padding(.vertical, 8)
                            .background(Color(.secondarySystemBackground))
                            .cornerRadius(8)
                            .contentShape(Rectangle())
                            .onTapGesture { query = keyword; onSelect(keyword) }
                        }
                    }
                    .padding(.horizontal)
                }
            }
        }
        .padding(.top, 16)
    }
}

private struct ResultsList: View {
    let results: [(source: SstsSource, result: SstsSearchResult)]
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
