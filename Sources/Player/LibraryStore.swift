import Foundation
import SwiftUI

/// 书架条目：收藏 + 每本/每集进度（对齐 ssts 的书架与断点续播）
public struct LibraryItem: Codable, Identifiable, Hashable {
    public var id: String { "\(sourceID)||\(book.bookUrl)" }
    public let sourceID: String
    public var book: SstsBook
    public var episodes: [SstsEpisode]
    public var episodeProgress: [String: TimeInterval]   // episodeURL -> 已播放秒数
    public var lastPlayedEpisodeURL: String
    public var addedAt: Date
    public var isFinished: Bool

    public init(sourceID: String, book: SstsBook, episodes: [SstsEpisode] = [],
                episodeProgress: [String: TimeInterval] = [:], lastPlayedEpisodeURL: String = "",
                addedAt: Date = Date(), isFinished: Bool = false) {
        self.sourceID = sourceID
        self.book = book
        self.episodes = episodes
        self.episodeProgress = episodeProgress
        self.lastPlayedEpisodeURL = lastPlayedEpisodeURL
        self.addedAt = addedAt
        self.isFinished = isFinished
    }
}

@MainActor
public final class LibraryStore: ObservableObject {
    public static let shared = LibraryStore()

    @Published public private(set) var items: [LibraryItem] = []
    private var fileURL: URL?

    public func configure(dataDirectory: URL) {
        self.fileURL = dataDirectory.appendingPathComponent("library.json")
        load()
    }

    private func load() {
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let list = try? JSONDecoder().decode([LibraryItem].self, from: data) else { return }
        self.items = list
    }

    private func save() {
        guard let fileURL, let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: fileURL, atomically: true)
    }

    public func addOrUpdate(sourceID: String, book: SstsBook, episodes: [SstsEpisode]) {
        let key = "\(sourceID)||\(book.bookUrl)"
        if let idx = items.firstIndex(where: { $0.id == key }) {
            items[idx].book = book
            items[idx].episodes = episodes
        } else {
            var item = LibraryItem(sourceID: sourceID, book: book)
            item.episodes = episodes
            items.insert(item, at: 0)
        }
        save()
    }

    public func remove(_ item: LibraryItem) {
        items.removeAll { $0.id == item.id }
        save()
    }

    public func contains(sourceID: String, bookURL: String) -> Bool {
        items.contains { $0.sourceID == sourceID && $0.book.bookUrl == bookURL }
    }

    public func progress(for itemID: String, episodeURL: String) -> TimeInterval {
        items.first { $0.id == itemID }?.episodeProgress[episodeURL] ?? 0
    }

    public func setProgress(itemID: String, episodeURL: String, seconds: TimeInterval) {
        guard let idx = items.firstIndex(where: { $0.id == itemID }) else { return }
        items[idx].episodeProgress[episodeURL] = seconds
        items[idx].lastPlayedEpisodeURL = episodeURL
        save()
    }

    public func markFinished(_ itemID: String) {
        guard let idx = items.firstIndex(where: { $0.id == itemID }) else { return }
        items[idx].isFinished = true
        save()
    }
}
