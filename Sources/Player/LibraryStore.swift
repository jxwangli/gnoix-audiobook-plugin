import Foundation
import SwiftUI

/// 书架条目：收藏 + 每本/每集进度（对齐 ssts 的书架与断点续播）
public struct LibraryItem: Codable, Identifiable, Hashable {
    public var id: String { "\(sourceID)||\(book.bookUrl)" }
    public let sourceID: String
    public var book: SstsBook
    public var episodes: [SstsEpisode]
    public var episodeProgress: [String: TimeInterval]   // episodeURL -> 已播放秒数
    /// 【v1.1.11】已听完的分集（对齐 5.8.1 目录里「已听完」标记）：播完一集即记入，跨会话保留
    public var finishedEpisodes: Set<String> = []
    public var lastPlayedEpisodeURL: String
    public var addedAt: Date
    public var isFinished: Bool
    public var category: String = ""        // 书架分类（对齐 5.8.1 BookRecord.category），""=未分类
    public var lastPlayedAt: Date?          // 最近播放排序（对齐 5.8.1 BookRecord.lastPlayed）

    /// 【v1.2.0】官方详情页状态文案：完结/连载 + 已完成进度
    public var statusText: String {
        var parts: [String] = []
        if isFinished { parts.append("已完结") }
        else if !book.status.isEmpty { parts.append(book.status) }
        if parts.isEmpty { parts.append("连载中") }
        return parts.joined()
    }

    public init(sourceID: String, book: SstsBook, episodes: [SstsEpisode] = [],
                episodeProgress: [String: TimeInterval] = [:], finishedEpisodes: Set<String> = [],
                lastPlayedEpisodeURL: String = "",
                addedAt: Date = Date(), isFinished: Bool = false,
                category: String = "", lastPlayedAt: Date? = nil) {
        self.sourceID = sourceID
        self.book = book
        self.episodes = episodes
        self.episodeProgress = episodeProgress
        self.finishedEpisodes = finishedEpisodes
        self.lastPlayedEpisodeURL = lastPlayedEpisodeURL
        self.addedAt = addedAt
        self.isFinished = isFinished
        self.category = category
        self.lastPlayedAt = lastPlayedAt
    }

    // 【v1.7.0】自定义解码：旧 library.json 缺 category/lastPlayedAt 时容错，避免整个书架丢失
    private enum CodingKeys: String, CodingKey {
        case sourceID, book, episodes, episodeProgress, finishedEpisodes, lastPlayedEpisodeURL, addedAt, isFinished, category, lastPlayedAt
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sourceID = try c.decode(String.self, forKey: .sourceID)
        book = try c.decode(SstsBook.self, forKey: .book)
        episodes = try c.decodeIfPresent([SstsEpisode].self, forKey: .episodes) ?? []
        episodeProgress = try c.decodeIfPresent([String: TimeInterval].self, forKey: .episodeProgress) ?? [:]
        finishedEpisodes = try c.decodeIfPresent(Set<String>.self, forKey: .finishedEpisodes) ?? []
        lastPlayedEpisodeURL = try c.decodeIfPresent(String.self, forKey: .lastPlayedEpisodeURL) ?? ""
        addedAt = try c.decodeIfPresent(Date.self, forKey: .addedAt) ?? Date()
        isFinished = try c.decodeIfPresent(Bool.self, forKey: .isFinished) ?? false
        category = try c.decodeIfPresent(String.self, forKey: .category) ?? ""
        lastPlayedAt = try c.decodeIfPresent(Date.self, forKey: .lastPlayedAt)
    }
}

@MainActor
public final class LibraryStore: ObservableObject {
    public static let shared = LibraryStore()

    @Published public private(set) var items: [LibraryItem] = []
    @Published public private(set) var categoryList: [String] = []   // 【v1.7.0】独立持久化的分类名（支持空分类）
    private var fileURL: URL?
    private var categoryFileURL: URL?
    // 【v1.1.0】进度写盘节流：记录上次落盘的 (itemID, episodeURL, 秒数)，
    // 避免 0.25 秒一次的 timeObserver 反复把含数千集的 library.json 全量写盘造成卡顿。
    private var lastSavedKey = ""
    private var lastSavedSeconds: TimeInterval = -100

    public func configure(dataDirectory: URL) {
        self.fileURL = dataDirectory.appendingPathComponent("library.json")
        self.categoryFileURL = dataDirectory.appendingPathComponent("library_categories.json")
        load()
        loadCategories()
    }

    private func load() {
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let list = try? JSONDecoder().decode([LibraryItem].self, from: data) else { return }
        // 【v1.1.5】按书名合并同名条目：历史版本/多源收藏会在书架堆多条同名书。
        // 合并后写回磁盘，之后收藏同名只更新主条目，不再新增。
        let merged = dedupByTitle(list)
        self.items = merged
        if merged.count != list.count { save() }
    }

    /// 规范化书名：忽略空白与大小写差异（"穿进 赛博" == "穿进赛博"）
    private func normalizedTitle(_ s: String) -> String {
        String(s.filter { !$0.isWhitespace }.lowercased())
    }

    /// 按书名去重：优先保留有播放进度/最近播放的条目作主条目，
    /// 其余同名条目的进度取并集(取较大值)、目录取最全，避免进度与集数丢失。
    private func dedupByTitle(_ list: [LibraryItem]) -> [LibraryItem] {
        let sorted = list.sorted { a, b in
            let ap = a.episodeProgress.values.contains { $0 > 0 }
            let bp = b.episodeProgress.values.contains { $0 > 0 }
            if ap != bp { return ap }          // 有进度的优先做主条目
            let at = a.lastPlayedAt ?? a.addedAt
            let bt = b.lastPlayedAt ?? b.addedAt
            return at > bt                      // 其次最近播放/加入的优先
        }
        var result: [LibraryItem] = []
        for item in sorted {
            let key = normalizedTitle(item.book.title)
            if let idx = result.firstIndex(where: { normalizedTitle($0.book.title) == key }) {
                merge(item, into: &result[idx])
            } else {
                result.append(item)
            }
        }
        return result.sorted { $0.addedAt > $1.addedAt }  // 书架默认按加入时间倒序
    }

    /// 把 other 合并进 main：进度取并集较大值、目录取更全、最近播放取更新
    private func merge(_ other: LibraryItem, into main: inout LibraryItem) {
        for (url, sec) in other.episodeProgress {
            main.episodeProgress[url] = max(main.episodeProgress[url] ?? 0, sec)
        }
        main.finishedEpisodes.formUnion(other.finishedEpisodes)
        if other.episodes.count > main.episodes.count { main.episodes = other.episodes }
        let ot = other.lastPlayedAt ?? other.addedAt
        let mt = main.lastPlayedAt ?? main.addedAt
        if ot > mt {
            main.lastPlayedAt = other.lastPlayedAt ?? other.addedAt
            main.lastPlayedEpisodeURL = other.lastPlayedEpisodeURL
        }
        main.isFinished = main.isFinished || other.isFinished
    }

    private func save() {
        guard let fileURL, let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    private func loadCategories() {
        guard let categoryFileURL, let data = try? Data(contentsOf: categoryFileURL),
              let list = try? JSONDecoder().decode([String].self, from: data) else { return }
        self.categoryList = list
    }
    private func saveCategories() {
        guard let categoryFileURL, let data = try? JSONEncoder().encode(categoryList) else { return }
        try? data.write(to: categoryFileURL, options: .atomic)
    }

    public func addOrUpdate(sourceID: String, book: SstsBook, episodes: [SstsEpisode]) {
        // 【v1.1.5】按书名合并：同名书不再因 sourceID/bookUrl 不同新增多条。
        // 命中同名条目时只更新 book 简介/封面与目录，**不改 sourceID/bookUrl/id**，
        // 避免播放器的 currentItemID 失效导致进度写不进去。
        let titleKey = normalizedTitle(book.title)
        if let idx = items.firstIndex(where: { normalizedTitle($0.book.title) == titleKey }) {
            var merged = items[idx].book
            // 保留主条目的 bookUrl，仅补齐简介/封面/作者等展示字段
            if book.intro.isEmpty == false { merged.intro = book.intro }
            if book.coverUrl.isEmpty == false { merged.coverUrl = book.coverUrl }
            if book.author.isEmpty == false { merged.author = book.author }
            if book.artist.isEmpty == false { merged.artist = book.artist }
            if book.status.isEmpty == false { merged.status = book.status }
            items[idx].book = merged
            if episodes.count >= items[idx].episodes.count { items[idx].episodes = episodes }
        } else {
            var item = LibraryItem(sourceID: sourceID, book: book)
            item.episodes = episodes
            items.insert(item, at: 0)
        }
        save()
    }

    /// 【v1.1.5】按书名判断是否在书架（兼容旧签名：sourceID+bookURL 精确匹配仍优先）
    public func containsTitle(_ title: String) -> Bool {
        let key = normalizedTitle(title)
        return items.contains { normalizedTitle($0.book.title) == key }
    }

    public func remove(_ item: LibraryItem) {
        items.removeAll { $0.id == item.id }
        save()
    }

    public func contains(sourceID: String, bookURL: String) -> Bool {
        items.contains { $0.sourceID == sourceID && $0.book.bookUrl == bookURL }
    }

    /// 【v1.1.0】仅更新封面：详情页从 bookDetail 拿到真实封面后回写，
    /// 不覆盖 episodes / 进度（避免进入详情页就把播放记录冲掉）。
    public func updateCover(itemID: String, coverURL: String) {
        guard !coverURL.isEmpty, let idx = items.firstIndex(where: { $0.id == itemID }) else { return }
        if items[idx].book.coverUrl == coverURL { return }
        items[idx].book.coverUrl = coverURL
        save()
    }

    public func progress(for itemID: String, episodeURL: String) -> TimeInterval {
        // 【v1.1.5】精确 id 优先，episodeURL 兜底（同名合并跨源场景）
        if let exact = items.first(where: { $0.id == itemID }) {
            return exact.episodeProgress[episodeURL] ?? 0
        }
        return items.first { $0.episodes.contains { $0.url == episodeURL } }?.episodeProgress[episodeURL] ?? 0
    }

    /// 【v1.4.0】章节行「已听完」标记：整本标记完成。
    public func isFinished(itemID: String) -> Bool {
        items.first { $0.id == itemID }?.isFinished ?? false
    }

    public func setProgress(itemID: String, episodeURL: String, seconds: TimeInterval) {
        // 【v1.1.5】精确 id 优先；同名合并后 id 可能变化，用 episodeURL 兜底反查主条目，
        // 保证从任意书源播放同名书，进度都能写回合并后的那一条。
        var found = items.firstIndex(where: { $0.id == itemID })
        if found == nil {
            found = items.firstIndex(where: { $0.episodes.contains { $0.url == episodeURL } })
        }
        guard let idx = found else { return }
        items[idx].episodeProgress[episodeURL] = seconds
        items[idx].lastPlayedEpisodeURL = episodeURL
        items[idx].lastPlayedAt = Date()   // 【v1.7.0】最近播放排序
        // 【v1.1.0】节流：内存进度每次都更新（切集/续播能读到实时值），
        // 但只有跨过 5 秒阈值、或换了分集时才真正写盘，大幅降低大 JSON 写盘频率。
        let key = "\(itemID)||\(episodeURL)"
        if key != lastSavedKey || abs(seconds - lastSavedSeconds) >= 5 {
            lastSavedKey = key
            lastSavedSeconds = seconds
            save()
        }
    }

    /// 【v1.1.11】标记某分集已听完（播完/片尾跳过后调用；按 episodeURL 兜底反查同名合并条目）
    public func markEpisodeFinished(itemID: String, episodeURL: String) {
        var found = items.firstIndex(where: { $0.id == itemID })
        if found == nil {
            found = items.firstIndex(where: { $0.episodes.contains { $0.url == episodeURL } })
        }
        guard let idx = found, !episodeURL.isEmpty else { return }
        items[idx].finishedEpisodes.insert(episodeURL)
        items[idx].episodeProgress[episodeURL] = items[idx].episodeProgress[episodeURL] ?? 0
        items[idx].lastPlayedEpisodeURL = episodeURL
        items[idx].lastPlayedAt = Date()
        save()
    }

    /// 【v1.1.11】该分集是否已听完
    public func isEpisodeFinished(itemID: String, episodeURL: String) -> Bool {
        let it = items.first { $0.id == itemID }
            ?? items.first { $0.episodes.contains { $0.url == episodeURL } }
        return it?.finishedEpisodes.contains(episodeURL) ?? false
    }

    /// 【v1.1.32】重听已听完的分集：清除历史进度与「已听完」标记，使其从头播放并可正常续播本次重听。
    /// 播完的分集进度停在末尾，若不清除会导致再次点播时 seek 到结尾立即跳走（表现为"听不了"）。
    public func restartEpisode(itemID: String, episodeURL: String) {
        var found = items.firstIndex(where: { $0.id == itemID })
        if found == nil {
            found = items.firstIndex(where: { $0.episodes.contains { $0.url == episodeURL } })
        }
        guard let idx = found, !episodeURL.isEmpty else { return }
        items[idx].finishedEpisodes.remove(episodeURL)
        items[idx].episodeProgress[episodeURL] = 0
        save()
    }

    /// 【v1.1.0】强制把节流中的进度落盘（暂停/切集/退出时调用，避免最后几秒丢失）
    public func flushProgress() {
        guard !lastSavedKey.isEmpty else { return }
        save()
        lastSavedSeconds = -100   // 复位，确保下次同位置变化会再次落盘
    }

    public func markFinished(_ itemID: String) {
        guard let idx = items.firstIndex(where: { $0.id == itemID }) else { return }
        items[idx].isFinished = true
        save()
    }

    // MARK: - 【v1.7.0】分类管理（对齐 5.8.1 GroupNameSheet / 移动到分类）

    /// 所有分类名（独立列表 + 书籍中出现的分类，去重、保持顺序）
    public var categories: [String] {
        var seen: [String] = []
        for c in categoryList where !c.isEmpty && !seen.contains(c) { seen.append(c) }
        for it in items where !it.category.isEmpty && !seen.contains(it.category) { seen.append(it.category) }
        return seen
    }

    /// 新建分类（支持空分类）
    public func addCategory(_ name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, !categories.contains(n) else { return }
        categoryList.append(n)
        saveCategories()
    }

    /// 某分类下的书籍数量
    public func count(in category: String) -> Int {
        if category.isEmpty { return items.filter { $0.category.isEmpty }.count }
        return items.filter { $0.category == category }.count
    }

    /// 移动单本书到分类（""=未分类）
    public func move(_ item: LibraryItem, to category: String) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[idx].category = category
        save()
    }

    /// 移动整个分类（用于改分类名）
    public func renameCategory(_ old: String, to new: String) {
        let trimmed = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        for i in items.indices where items[i].category == old { items[i].category = trimmed }
        for i in categoryList.indices where categoryList[i] == old { categoryList[i] = trimmed }
        save(); saveCategories()
    }

    /// 删除分类（该分类下的书移回未分类，书本身不删）
    public func deleteCategory(_ category: String) {
        for i in items.indices where items[i].category == category { items[i].category = "" }
        categoryList.removeAll { $0 == category }
        save(); saveCategories()
    }

    /// 最近播放（按 lastPlayedAt 倒序，有无播放记录均可）
    public var recentlyPlayed: [LibraryItem] {
        items.filter { !$0.lastPlayedEpisodeURL.isEmpty }
            .sorted { ($0.lastPlayedAt ?? $0.addedAt) > ($1.lastPlayedAt ?? $1.addedAt) }
    }

    /// 【v1.7.0】删除全部播放记录（保留书架/书签/下载）
    public func clearPlaybackRecords() {
        for i in items.indices {
            items[i].episodeProgress = [:]
            items[i].finishedEpisodes = []
            items[i].lastPlayedEpisodeURL = ""
            items[i].lastPlayedAt = nil
        }
        save()
    }
}
