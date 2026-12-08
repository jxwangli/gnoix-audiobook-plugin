import SwiftUI

/// 【v1.1.3】独立搜索页：按官方 5.8.1 真图对齐。
/// 搜索框 + 源筛选标签行（描边胶囊）+ 验证胶囊 + 搜索进度 + 平铺结果列表（橙色源徽章）+ 搜索历史。
struct SearchView: View {
    @EnvironmentObject private var registry: SourceRegistry
    @EnvironmentObject private var settings: AppSettingsStore
    @State private var query = ""
    @State private var results: [(source: SstsSource, result: SstsSearchResult)] = []
    @State private var outcomes: [SourceRegistry.SearchOutcome] = []
    @State private var searching = false
    @State private var searched = false
    @State private var filterSourceID = ""   // "" = 全部

    /// 源筛选标签：全部 + 有结果的源
    private var filterSources: [(id: String, name: String, count: Int)] {
        var arr: [(String, String, Int)] = []
        for o in outcomes where !o.failed && o.count > 0 {
            arr.append((o.source.id, o.source.name, o.count))
        }
        return arr.map { (id: $0.0, name: $0.1, count: $0.2) }
    }

    private var totalCount: Int { outcomes.reduce(0) { $0 + $1.count } }
    private var okSources: Int { outcomes.filter { !$0.failed }.count }
    private var failedSources: Int { outcomes.filter { $0.failed }.count }

    /// 需要人机验证的源（对齐 5.8.1「🛡源名·验证」胶囊）
    private var verifySources: [String] {
        let failed = outcomes.filter { $0.failed }
        let loginOnes = failed.filter { $0.source.hasLogin }.map { $0.source.name }
        if !loginOnes.isEmpty { return Array(loginOnes.prefix(8)) }
        return Array(failed.prefix(8).map { $0.source.name })
    }

    private var filteredResults: [(source: SstsSource, result: SstsSearchResult)] {
        if filterSourceID.isEmpty { return results }
        return results.filter { $0.source.id == filterSourceID }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // 【v1.1.3】对齐官方 5.8.1：顶部直接搜索框，无大标题/版本水印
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

                if searching && outcomes.isEmpty {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("正在搜索… \(outcomes.count)/\(registry.searchableSources.count)")
                            .font(.caption).foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if searched {
                    if !outcomes.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                FilterChip(title: "全部 \(totalCount)", selected: filterSourceID.isEmpty) {
                                    filterSourceID = ""
                                }
                                ForEach(filterSources, id: \.id) { f in
                                    FilterChip(title: "\(f.name) \(f.count)", selected: filterSourceID == f.id) {
                                        filterSourceID = f.id
                                    }
                                }
                            }
                            .padding(.horizontal).padding(.vertical, 8)
                        }
                        // 【v1.1.3】验证胶囊（官方：🛡源名·验证 横排）
                        if !verifySources.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(verifySources, id: \.self) { name in
                                        HStack(spacing: 3) {
                                            Image(systemName: "checkmark.shield")
                                            Text("\(name)·验证")
                                        }
                                        .font(.caption2).foregroundColor(.secondary)
                                        .padding(.horizontal, 9).padding(.vertical, 5)
                                        .background(Color(.secondarySystemBackground)).cornerRadius(13)
                                    }
                                }
                                .padding(.horizontal)
                            }
                        }
                        // 搜索进度 / 结果统计
                        if searching {
                            HStack(spacing: 4) {
                                ProgressView().scaleEffect(0.6)
                                Text("正在搜索… \(outcomes.count)/\(registry.searchableSources.count)")
                            }
                            .font(.caption2).foregroundColor(.secondary).padding(.horizontal)
                        } else {
                            HStack {
                                Text("共 \(totalCount) 个结果，来自 \(okSources) 个源")
                                if failedSources > 0 {
                                    Text("，\(failedSources) 个源失败").foregroundColor(.secondary)
                                }
                                Spacer()
                            }
                            .font(.caption2).foregroundColor(.secondary).padding(.horizontal)
                        }
                    }
                    if filteredResults.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "magnifyingglass").font(.system(size: 44)).foregroundColor(.secondary)
                            Text("没有找到“\(query)”相关结果").font(.subheadline).foregroundColor(.secondary)
                            Text("可尝试其他关键词，或到设置 → 插件检查书源是否启用")
                                .font(.caption2).foregroundColor(.secondary).multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ResultsList(results: filteredResults)
                    }
                } else {
                    SearchHistoryView(query: $query, onSelect: { performSearch(keyword: $0) })
                }
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
        }
        .onReceive(NotificationCenter.default.publisher(for: .audiobookOpenSearchWithKeyword)) { note in
            if let kw = note.object as? String, !kw.isEmpty {
                performSearch(keyword: kw)
            }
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
        outcomes = []
        filterSourceID = ""

        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(settings.searchTimeout) * 1_000_000_000)
            searching = false
        }

        Task { @MainActor in
            await registry.aggregateSearch(keywords: kw) { source, result in
                if !self.results.contains(where: { $0.source.id == source.id }) {
                    self.results.append((source, result))
                }
                self.searching = false
            } onOutcome: { outcome in
                self.outcomes.append(outcome)
            } onFinish: {
                self.searching = false
            }
        }
    }
}

private struct FilterChip: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.caption)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .foregroundColor(selected ? .orange : .secondary)
                .background(selected ? Color.orange.opacity(0.12) : Color.clear)
                .overlay(RoundedRectangle(cornerRadius: 14)
                    .stroke(selected ? Color.orange.opacity(0.6) : Color(.systemGray4), lineWidth: 1))
                .cornerRadius(14)
        }
        .buttonStyle(.plain)
    }
}

/// 搜索历史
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
        // 【v1.1.3】官方 5.8.1 真图：平铺列表（无分组卡片/无右箭头），每行带橙色源徽章。
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(results, id: \.source.id) { group in
                    ForEach(group.result.books) { book in
                        NavigationLink(value: BookRoute(sourceID: group.source.id, book: book)) {
                            SearchResultRow(book: book, sourceName: group.source.name, sourceID: group.source.id)
                        }
                        .buttonStyle(.plain)
                        Divider().padding(.leading, 66)
                    }
                }
            }
        }
        .navigationDestination(for: BookRoute.self) { route in
            SourceBookDetailView(sourceID: route.sourceID, book: route.book)
        }
    }
}

/// 【v1.1.3】搜索结果行：官方 5.8.1 真图——封面 + 标题 + 佚名·作者 + 简介 + 橙色源徽章 + 连载状态。
private struct SearchResultRow: View {
    let book: SstsBook
    let sourceName: String
    var sourceID: String = ""
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            CoverImage(url: book.coverUrl, sourceID: sourceID, fallbackTitle: book.title)
                .frame(width: 56, height: 76).clipped().cornerRadius(5)
            VStack(alignment: .leading, spacing: 4) {
                Text(book.title).font(.subheadline).lineLimit(1).foregroundColor(.primary)
                let presenter = [book.author, book.artist].filter { !$0.isEmpty }.joined(separator: "·")
                Text(presenter.isEmpty ? sourceName : presenter)
                    .font(.caption).foregroundColor(.secondary).lineLimit(1)
                if !book.intro.isEmpty {
                    Text(book.intro).font(.caption2).foregroundColor(.secondary).lineLimit(2)
                }
                HStack(spacing: 6) {
                    Text(sourceName).font(.caption2).foregroundColor(.orange)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Color.orange.opacity(0.12)).cornerRadius(3)
                    if !book.status.isEmpty {
                        Text(book.status).font(.caption2).foregroundColor(.secondary).lineLimit(1)
                    }
                }
            }
        }
        .padding(.vertical, 6).padding(.horizontal)
    }
}
