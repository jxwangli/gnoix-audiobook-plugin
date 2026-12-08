import Foundation
import SwiftUI

/// 【v1.1.7】换源/预热服务：借鉴官方音乐(主备音源协同/预热直链)与小说(换源可读优先)插件。
/// 职责：
///  1. 下一集音频预热缓存 —— 播放当前集时预取下一集直链，切集秒开。
///  2. 跨源换源解析 —— 播放失败时，按书名找其他书源的同名书，取对应章节索引，解析可播地址。
///  3. 源失败统计联动 —— 成功清零、失败累计（由 SourceRegistry 负责持久化与自动禁用）。
@MainActor
final class SourceSwitchService {
    static let shared = SourceSwitchService()

    /// 预热缓存：key = itemID||episodeURL，value = 解析好的可播地址。
    private var prewarmCache: [String: SstsJSEngine.SstsAudioInfo] = [:]
    private let cacheLock = NSLock()
    private init() {}

    private func cacheKey(_ itemID: String, _ episodeURL: String) -> String { "\(itemID)||\(episodeURL)" }

    /// 读取预热命中（供 adjacentProvider 切集时用，命中即免解析）
    func takePrewarmed(itemID: String, episodeURL: String) -> SstsJSEngine.SstsAudioInfo? {
        cacheLock.lock(); defer { cacheLock.unlock() }
        return prewarmCache.removeValue(forKey: cacheKey(itemID, episodeURL))
    }

    /// 预热下一集：找到当前集的下一集，后台解析音频地址存入缓存。
    func prewarmNext(itemID: String?, episodeURL: String?) async {
        guard let itemID, let episodeURL,
              let item = LibraryStore.shared.items.first(where: { $0.id == itemID }),
              let idx = item.episodes.firstIndex(where: { $0.url == episodeURL }),
              item.episodes.indices.contains(idx + 1) else { return }
        let next = item.episodes[idx + 1]
        let key = cacheKey(itemID, next.url)
        cacheLock.lock()
        let exists = prewarmCache[key] != nil
        cacheLock.unlock()
        if exists { return }
        guard let source = SourceRegistry.shared.source(byID: item.sourceID) else { return }
        let info = await Task.detached { source.engine.audioInfo(source, episodeUrl: next.url) }.value
        guard !info.url.isEmpty else { return }
        cacheLock.lock()
        prewarmCache[key] = info
        // 只保留最近 20 条，防止内存膨胀
        if prewarmCache.count > 20 {
            let oldest = prewarmCache.keys.prefix(prewarmCache.count - 20)
            oldest.forEach { prewarmCache.removeValue(forKey: $0) }
        }
        cacheLock.unlock()
    }

    /// 候选源条目（供换源面板展示）
    struct Candidate: Identifiable {
        let id: String
        let source: SstsSource
        let book: SstsBook
        let chapterIndex: Int
        let chapterCount: Int
    }

    /// 列出其他源的同名书候选（仅搜索，不解析音频，供 UI 快速展示）。
    func listCandidates(itemID: String?, episodeURL: String?, excludeSourceID: String? = nil) async -> [Candidate] {
        guard let itemID, let item = LibraryStore.shared.items.first(where: { $0.id == itemID }) else { return [] }
        let bookTitle = item.book.title
        guard !bookTitle.isEmpty else { return [] }
        let currentIndex = item.episodes.firstIndex(where: { $0.url == episodeURL }) ?? 0
        // 先在 MainActor 备好每个源的独立引擎（与 aggregateSearch 同模式），避免在非隔离闭包访问 @MainActor 单例
        var prepared: [(SstsSource, SstsJSEngine, SstsSource)] = []
        for src in SourceRegistry.shared.searchableSources {
            if let excludeSourceID, src.id == excludeSourceID { continue }
            if let (eng, s) = SourceRegistry.shared.engineAndSource(for: src.id) {
                prepared.append((src, eng, s))
            }
        }
        let pairs = await withTaskGroup(of: (SstsSource, SstsBook)?.self) { group -> [(SstsSource, SstsBook)] in
            for (display, eng, s) in prepared {
                group.addTask {
                    let res = eng.search(s, keywords: bookTitle, page: 1)
                    let hit = res.books.first { $0.title == bookTitle }
                        ?? res.books.first { !bookTitle.isEmpty && ($0.title.contains(bookTitle) || bookTitle.contains($0.title)) }
                    guard let hit else { return nil }
                    return (display, hit)
                }
            }
            var out: [(SstsSource, SstsBook)] = []
            for await pair in group { if let pair { out.append(pair) } }
            return out
        }
        // 拉目录取章节数（并发），按同名优先排序
        var result: [Candidate] = []
        for (src, book) in pairs {
            let detail = await Task.detached { src.engine.bookDetail(src, bookUrl: book.bookUrl, loadEpisodes: true) }.value
            result.append(Candidate(id: src.id, source: src, book: book,
                                    chapterIndex: min(currentIndex, max(0, detail.episodes.count - 1)),
                                    chapterCount: detail.episodes.count))
        }
        return result.sorted { $0.book.title == bookTitle && $1.book.title != bookTitle }
    }

    /// 按指定候选切源解析音频（面板点选用）
    func resolve(candidate: Candidate, itemID: String) async -> AutoNextEpisode? {
        let pref = BookPrefsStore.shared.pref(for: itemID)
        let cover = pref.coverOverride.isEmpty ? candidate.book.coverUrl : pref.coverOverride
        // 拆成独立 Sendable 值再捕获，避免 Task.detached 捕获非 Sendable 的 Candidate
        let source = candidate.source
        let bookUrl = candidate.book.bookUrl
        let chIdx = candidate.chapterIndex
        let detail = await Task.detached {
            source.engine.bookDetail(source, bookUrl: bookUrl, loadEpisodes: true)
        }.value
        guard detail.episodes.indices.contains(chIdx) else { return nil }
        let ep = detail.episodes[chIdx]
        let epURL = ep.url
        let epTitle = ep.title
        let info = await Task.detached {
            source.engine.audioInfo(source, episodeUrl: epURL)
        }.value
        guard !info.url.isEmpty else { return nil }
        let newItemID = "\(source.id)||\(bookUrl)"
        SourceRegistry.shared.recordSuccess(sourceID: source.id)
        return AutoNextEpisode(url: info.url, title: epTitle, headers: info.headers,
                               itemID: newItemID, episodeURL: epURL, coverURL: cover,
                               resumeAt: 0, speed: pref.speed, sourceID: source.id)
    }

    /// 换源：按书名搜索其他源的同名书，取与当前章节索引对应的章节，解析可播地址。
    /// - excludeSourceID: 排除当前失败的源
    /// - targetIndex: 当前章节在目录中的索引（用于对齐章节）
    func switchSource(itemID: String?, episodeURL: String?, title: String,
                      excludeSourceID: String? = nil) async -> AutoNextEpisode? {
        guard let itemID, let item = LibraryStore.shared.items.first(where: { $0.id == itemID }) else { return nil }
        let bookTitle = item.book.title
        guard !bookTitle.isEmpty else { return nil }
        let currentIndex = item.episodes.firstIndex(where: { $0.url == episodeURL }) ?? 0
        let pref = BookPrefsStore.shared.pref(for: itemID)
        let cover = pref.coverOverride.isEmpty ? item.book.coverUrl : pref.coverOverride

        // 先在 MainActor 备好独立引擎，再并发搜索（与 aggregateSearch 同模式）
        var prepared: [(SstsSource, SstsJSEngine, SstsSource)] = []
        for src in SourceRegistry.shared.searchableSources {
            if let excludeSourceID, src.id == excludeSourceID { continue }
            if let (eng, s) = SourceRegistry.shared.engineAndSource(for: src.id) {
                prepared.append((src, eng, s))
            }
        }
        let candidates = await withTaskGroup(of: (SstsSource, SstsBook)?.self) { group -> [(SstsSource, SstsBook)] in
            for (display, eng, s) in prepared {
                group.addTask {
                    let res = eng.search(s, keywords: bookTitle, page: 1)
                    // 优先完全同名，其次书名互相包含
                    let hit = res.books.first { $0.title == bookTitle }
                        ?? res.books.first { !bookTitle.isEmpty && ($0.title.contains(bookTitle) || bookTitle.contains($0.title)) }
                    guard let hit else { return nil }
                    return (display, hit)
                }
            }
            var out: [(SstsSource, SstsBook)] = []
            for await pair in group { if let pair { out.append(pair) } }
            return out
        }

        // 逐个候选尝试：拉目录 → 取对应章节 → 解析音频，成功即返回（可读优先）
        for (src, book) in candidates {
            let source = src
            let bookUrl = book.bookUrl
            let detail = await Task.detached {
                source.engine.bookDetail(source, bookUrl: bookUrl, loadEpisodes: true)
            }.value
            guard !detail.episodes.isEmpty else { continue }
            let idx = min(currentIndex, detail.episodes.count - 1)
            let ep = detail.episodes[idx]
            let epURL = ep.url
            let epTitle = ep.title
            let info = await Task.detached {
                source.engine.audioInfo(source, episodeUrl: epURL)
            }.value
            guard !info.url.isEmpty else { continue }
            let newItemID = "\(source.id)||\(bookUrl)"
            // 成功：当前源清零失败统计
            SourceRegistry.shared.recordSuccess(sourceID: source.id)
            return AutoNextEpisode(url: info.url, title: epTitle, headers: info.headers,
                                   itemID: newItemID, episodeURL: epURL, coverURL: cover,
                                   resumeAt: 0, speed: pref.speed, sourceID: source.id)
        }
        return nil
    }
}
