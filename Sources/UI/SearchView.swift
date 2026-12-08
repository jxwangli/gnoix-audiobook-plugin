import SwiftUI

/// 【v1.6.0】独立搜索页：对齐 5.8.1 SearchScreen。
/// 搜索框 + 源筛选标签行（全部N/各源N本）+ 结果统计（共X结果/Y源/Z失败）
/// + 需验证源标记 + 按源分组结果 + 搜索历史。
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

    /// 需要人机验证的源（对齐 5.8.1「需验证」警示条）
    /// 优先列出带登录/验证码标记的失败源；若无标记则退回失败源列表（最多 8 个），
    /// 避免旧包里失败源无 hasLogin 标记时警示条完全不出现。
    private var verifySources: [String] {
        let failed = outcomes.filter { $0.failed }
        let loginOnes = failed.filter { $0.source.hasLogin }.map { $0.source.name }
        if !loginOnes.isEmpty { return Array(loginOnes.prefix(8)) }
        return Array(failed.prefix(8).map { $0.source.name })
    }

    /// 按筛选过滤后的结果
    private var filteredResults: [(source: SstsSource, result: SstsSearchResult)] {
        if filterSourceID.isEmpty { return results }
        return results.filter { $0.source.id == filterSourceID }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // 【v1.1.2】官方 5.8.1 搜索页大标题（第二张截图顶部"搜索"）
                // 右侧版本水印：用于真机确认装的是新包（旧包无此水印，搜索页也没有大标题）
                HStack(alignment: .firstTextBaseline) {
                    Text("搜索")
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                    Spacer()
                    Text("v1.1.2").font(.caption2.weight(.semibold))
                        .foregroundColor(.white).padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Color.orange).cornerRadius(8)
                }
                .padding(.horizontal)
                .padding(.top, 2)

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

                if searching && outcomes.isEmpty {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("正在搜索 \(registry.searchableSources.count) 个源…")
                            .font(.caption).foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if searched {
                    // 源筛选标签行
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
                            .padding(.horizontal)
                            .padding(.vertical, 8)
                        }
                        // 统计行
                        HStack {
                            Text("共 \(totalCount) 个结果，来自 \(okSources) 个源")
                            if failedSources > 0 {
                                Text("，\(failedSources) 个源失败").foregroundColor(.secondary)
                            }
                            Spacer()
                        }
                        .font(.caption2).foregroundColor(.secondary)
                        .padding(.horizontal)
                        // 需验证提示
                        if !verifySources.isEmpty {
                            HStack(spacing: 4) {
                                Image(systemName: "exclamationmark.shield").foregroundColor(.orange)
                                Text("需验证：\(verifySources.joined(separator: "、"))")
                                    .font(.caption2).foregroundColor(.orange)
                                Spacer()
                            }
                            .padding(.horizontal)
                        }
                    }
                    // 结果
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
            // 【v1.5.0】对齐官方：大标题已用自定义 Text 渲染，此处用空标题避免与导航条小标题重复。
            // 注：Gnoix 容器内 NavigationStack 的 navigationTitle 大标题样式不稳定，自定义更可靠；
            // 保留导航条本身，确保 push 详情页时返回按钮正常。
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
        }
        // 【v1.4.0】详情页「搜索其它源」：接收预填关键词并自动搜索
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

        // 超时兜底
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
                .background(selected ? Color.orange : Color(.secondarySystemBackground))
                .foregroundColor(selected ? .white : .primary)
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
        // 【v1.5.0】官方 5.8.1：按源分组的白色圆角卡片，每行右侧 > 箭头（第二张截图）
        // insetGrouped 样式让每个 Section 呈现为独立白色卡片，header 显示"源名 N本"。
        List {
            ForEach(results, id: \.source.id) { group in
                Section {
                    ForEach(group.result.books) { book in
                        NavigationLink(value: BookRoute(sourceID: group.source.id, book: book)) {
                            SearchResultRow(book: book, sourceName: group.source.name, sourceID: group.source.id)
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
        .listStyle(.insetGrouped)
        .navigationDestination(for: BookRoute.self) { route in
            SourceBookDetailView(sourceID: route.sourceID, book: route.book)
        }
    }
}

/// 【v1.1.1】搜索结果行：对齐官方——封面 + 标题 + 侠名·作者 + 简介 + 连载状态，右侧由 NavigationLink 自动给 > 箭头。
private struct SearchResultRow: View {
    let book: SstsBook
    let sourceName: String
    var sourceID: String = ""
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            // 【v1.1.1】封面调大到接近官方竖图比例（原 46×62 偏小）
            CoverImage(url: book.coverUrl, sourceID: sourceID, fallbackTitle: book.title)
                .frame(width: 56, height: 76).clipped().cornerRadius(5)
            VStack(alignment: .leading, spacing: 4) {
                Text(book.title).font(.subheadline).lineLimit(1).foregroundColor(.primary)
                let presenter = [book.author, book.artist].filter { !$0.isEmpty }.joined(separator: "·")
                Text(presenter.isEmpty ? sourceName : presenter)
                    .font(.caption).foregroundColor(.secondary).lineLimit(1)
                // 【v1.1.1】恢复简介（用户要求保留信息，不靠删简介来抄官方样式）
                if !book.intro.isEmpty {
                    Text(book.intro).font(.caption2).foregroundColor(.secondary).lineLimit(2)
                }
                if !book.status.isEmpty {
                    Text(book.status).font(.caption2).foregroundColor(.secondary).lineLimit(1)
                }
            }
        }
        .padding(.vertical, 3)
    }
}
