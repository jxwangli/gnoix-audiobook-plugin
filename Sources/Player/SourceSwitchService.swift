import Foundation
import SwiftUI

/// 【v1.1.30】下一集音频预热服务。
/// 【v1.1.29→v1.1.30】按用户要求移除全部换源逻辑：
///   - 手动换源面板（SourceSwitchSheet）已于 v1.1.29 删除；
///   - 播放失败自动换源（switchSource/listCandidates/resolve + failoverProvider）于 v1.1.30 删除。
/// 现仅保留「下一集音频预热缓存」：播放当前集时预取下一集直链，切集秒开。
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
}
