import Foundation

/// 【v1.1.2】主动下载的章节记录（对齐 5.8.1「已下载」）
/// 关键区别：官方「已下载」只显示用户主动点下载按钮的章节（带书名/章节名），
/// 而播放时自动落盘的音频缓存（hash 名 m4a）不进入此列表。
/// 因此本 Store 与 AudioFileCache 分离：缓存仍用于离线秒开，下载列表只记录主动下载。
public struct DownloadedChapter: Codable, Identifiable, Hashable {
    public var id: String { episodeURL }
    public let episodeURL: String
    public let title: String
    public let bookTitle: String
    public let sourceID: String
    public let fileName: String
    public let sizeBytes: Int64
    public let addedAt: Date

    public init(episodeURL: String, title: String, bookTitle: String, sourceID: String,
                fileName: String, sizeBytes: Int64, addedAt: Date = Date()) {
        self.episodeURL = episodeURL
        self.title = title
        self.bookTitle = bookTitle
        self.sourceID = sourceID
        self.fileName = fileName
        self.sizeBytes = sizeBytes
        self.addedAt = addedAt
    }
}

/// 说明：与 LibraryStore 等一致采用普通 class（不加 @MainActor），
/// 所有 add/remove/configure 调用点均在主线程（View 的 MainActor.run / onAppear / Module 构建视图树）。
public final class DownloadStore: ObservableObject {
    public static let shared = DownloadStore()

    @Published public private(set) var items: [DownloadedChapter] = []
    /// 【v1.1.26】暂停全部下载：downloadRange 每集前检查，暂停则中止后续下载
    @Published public var isPaused: Bool = false
    private var fileURL: URL?

    public func configure(dataDirectory: URL) {
        self.fileURL = dataDirectory.appendingPathComponent("downloads.json")
        load()
    }

    private func load() {
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let list = try? JSONDecoder().decode([DownloadedChapter].self, from: data) else { return }
        self.items = list
    }

    private func save() {
        guard let fileURL, let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    /// 记录一次主动下载（本地文件已由 AudioFileCache 落盘）
    public func add(episodeURL: String, title: String, bookTitle: String, sourceID: String, localFile: URL?) {
        guard let localFile,
              let size = try? localFile.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return }
        let rec = DownloadedChapter(episodeURL: episodeURL, title: title, bookTitle: bookTitle,
                                    sourceID: sourceID, fileName: localFile.lastPathComponent,
                                    sizeBytes: Int64(size))
        if let idx = items.firstIndex(where: { $0.episodeURL == episodeURL }) {
            items[idx] = rec
        } else {
            items.insert(rec, at: 0)
        }
        save()
    }

    public func contains(episodeURL: String) -> Bool {
        items.contains { $0.episodeURL == episodeURL }
    }

    public func remove(episodeURL: String) {
        items.removeAll { $0.episodeURL == episodeURL }
        save()
    }

    /// 【v1.1.26】删除某本书的全部已下载章节（对齐 5.8.1 书籍卡片右侧垃圾桶）
    @discardableResult
    public func removeBook(sourceID: String, bookTitle: String) -> [String] {
        let matched = items.filter { $0.sourceID == sourceID && $0.bookTitle == bookTitle }
        items.removeAll { $0.sourceID == sourceID && $0.bookTitle == bookTitle }
        save()
        return matched.map { $0.fileName }
    }

    @discardableResult
    public func clearAll() -> Int {
        let n = items.count
        items.removeAll()
        save()
        return n
    }

    /// 主动下载记录对应的本地文件 URL
    public func localURL(for rec: DownloadedChapter, cacheDirectory: URL?) -> URL? {
        guard let base = cacheDirectory else { return nil }
        let url = base.appendingPathComponent(rec.fileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}
