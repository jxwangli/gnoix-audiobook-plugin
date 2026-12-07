import Foundation
import SwiftUI

/// 【v1.4.0】书签存储：对齐 5.8.1 的 Bookmarks/BookmarkSheet。
/// 每条书签记录：书ID + 分集URL + 播放位置(秒) + 备注 + 创建时间。持久化到 dataDirectory/bookmarks.json。
public struct Bookmark: Codable, Identifiable, Hashable {
    public var id: String { "\(bookID)||\(episodeURL)||\(Int(seconds))" }
    public var bookID: String
    public var bookTitle: String
    public var episodeURL: String
    public var episodeTitle: String
    public var seconds: TimeInterval
    public var note: String
    public var createdAt: Date

    public init(bookID: String = "", bookTitle: String = "", episodeURL: String = "",
                episodeTitle: String = "", seconds: TimeInterval = 0, note: String = "",
                createdAt: Date = Date()) {
        self.bookID = bookID
        self.bookTitle = bookTitle
        self.episodeURL = episodeURL
        self.episodeTitle = episodeTitle
        self.seconds = seconds
        self.note = note
        self.createdAt = createdAt
    }
}

@MainActor
public final class BookmarksStore: ObservableObject {
    public static let shared = BookmarksStore()

    @Published public private(set) var items: [Bookmark] = []
    private var fileURL: URL?

    public func configure(dataDirectory: URL) {
        self.fileURL = dataDirectory.appendingPathComponent("bookmarks.json")
        load()
    }

    private func load() {
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let list = try? JSONDecoder().decode([Bookmark].self, from: data) else { return }
        self.items = list.sorted { $0.createdAt > $1.createdAt }
    }

    private func save() {
        guard let fileURL, let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    public func add(_ bookmark: Bookmark) {
        // 同一位置已存在则更新备注，不重复添加
        if let idx = items.firstIndex(where: { $0.id == bookmark.id }) {
            items[idx].note = bookmark.note
        } else {
            items.insert(bookmark, at: 0)
        }
        save()
    }

    public func remove(_ bookmark: Bookmark) {
        items.removeAll { $0.id == bookmark.id }
        save()
    }

    /// 【v1.5.0】更新书签备注
    public func update(_ bookmark: Bookmark, note: String) {
        if let idx = items.firstIndex(where: { $0.id == bookmark.id }) {
            items[idx].note = note
            save()
        }
    }

    public func removeAll(bookID: String) {
        items.removeAll { $0.bookID == bookID }
        save()
    }

    public func clearAll() { items = []; save() }

    public func forBook(_ bookID: String) -> [Bookmark] { items.filter { $0.bookID == bookID } }
}
