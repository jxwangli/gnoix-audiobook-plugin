import Foundation
import SwiftUI

// MARK: - 单书设置（对齐 5.8.1 BookSettingsSheet）
/// 每本书独立的倍速 / 跳过片头片尾 / 封面覆盖，按书 ID（sourceID||bookUrl）存储。
public struct BookPreference: Codable, Equatable {
    public var speed: Float          // 0 = 跟随全局默认倍速
    public var skipIntro: Int        // -1 = 跟随全局
    public var skipOutro: Int        // -1 = 跟随全局
    public var coverOverride: String // 自定义封面（本地文件名或 http URL）
    public var note: String
    // 【v1.1.7】按剧集记住片头尾：用户在某集标记后，后续集自动应用相同位置。
    public var introMark: Int        // 记住的片头结束秒数，-1 = 未标记
    public var outroFromEnd: Int     // 记住的片尾距结尾秒数，-1 = 未标记

    public init(speed: Float = 0, skipIntro: Int = -1, skipOutro: Int = -1,
                coverOverride: String = "", note: String = "",
                introMark: Int = -1, outroFromEnd: Int = -1) {
        self.speed = speed
        self.skipIntro = skipIntro
        self.skipOutro = skipOutro
        self.coverOverride = coverOverride
        self.note = note
        self.introMark = introMark
        self.outroFromEnd = outroFromEnd
    }

    // 兼容旧 bookPrefs.json（缺 introMark/outroFromEnd 时不丢整本书设置）
    private enum CodingKeys: String, CodingKey {
        case speed, skipIntro, skipOutro, coverOverride, note, introMark, outroFromEnd
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        speed = try c.decodeIfPresent(Float.self, forKey: .speed) ?? 0
        skipIntro = try c.decodeIfPresent(Int.self, forKey: .skipIntro) ?? -1
        skipOutro = try c.decodeIfPresent(Int.self, forKey: .skipOutro) ?? -1
        coverOverride = try c.decodeIfPresent(String.self, forKey: .coverOverride) ?? ""
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        introMark = try c.decodeIfPresent(Int.self, forKey: .introMark) ?? -1
        outroFromEnd = try c.decodeIfPresent(Int.self, forKey: .outroFromEnd) ?? -1
    }
}

@MainActor
public final class BookPrefsStore: ObservableObject {
    public static let shared = BookPrefsStore()
    @Published public private(set) var prefs: [String: BookPreference] = [:]
    private var fileURL: URL?

    private init() {}

    public func configure(dataDirectory: URL) {
        self.fileURL = dataDirectory.appendingPathComponent("bookPrefs.json")
        load()
    }

    private func load() {
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let dict = try? JSONDecoder().decode([String: BookPreference].self, from: data) else { return }
        self.prefs = dict
    }

    private func save() {
        guard let fileURL, let data = try? JSONEncoder().encode(prefs) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    public func pref(for id: String) -> BookPreference { prefs[id] ?? BookPreference() }

    public func update(id: String, _ block: (inout BookPreference) -> Void) {
        var p = prefs[id] ?? BookPreference()
        block(&p)
        prefs[id] = p
        save()
    }

    public func remove(id: String) {
        prefs.removeValue(forKey: id)
        save()
    }
}

// MARK: - 收听统计（对齐 5.8.1 ListenStatsCard）
public struct DailyListen: Codable, Identifiable {
    public var id: String { day }
    public var day: String       // yyyy-MM-dd
    public var seconds: Double
    public init(day: String = "", seconds: Double = 0) {
        self.day = day; self.seconds = seconds
    }
}

@MainActor
public final class ListenStatsStore: ObservableObject {
    public static let shared = ListenStatsStore()
    @Published public private(set) var daily: [DailyListen] = []
    private var fileURL: URL?
    private var unsaved: Double = 0

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "zh_CN")
        return f
    }()

    private init() {}

    public func configure(dataDirectory: URL) {
        self.fileURL = dataDirectory.appendingPathComponent("listenStats.json")
        load()
    }

    private func load() {
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let list = try? JSONDecoder().decode([DailyListen].self, from: data) else { return }
        self.daily = list
    }

    private func save() {
        guard let fileURL, let data = try? JSONEncoder().encode(daily) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    /// 播放器逐帧上报增量秒数；累计到一定量再落盘，避免频繁写文件。
    public func add(seconds delta: Double) {
        guard delta > 0, delta < 30 else { return }
        let day = Self.dayFormatter.string(from: Date())
        if let i = daily.firstIndex(where: { $0.day == day }) {
            daily[i].seconds += delta
        } else {
            daily.append(DailyListen(day: day, seconds: delta))
        }
        unsaved += delta
        if unsaved >= 20 { unsaved = 0; save() }
    }

    public func flush() { if unsaved > 0 { unsaved = 0; save() } }

    public var todaySeconds: Double {
        let day = Self.dayFormatter.string(from: Date())
        return daily.first { $0.day == day }?.seconds ?? 0
    }

    public var totalSeconds: Double { daily.reduce(0) { $0 + $1.seconds } }

    /// 【v1.3.0】最近 7 天（含今天）的每日时长，缺失日期补 0，供柱状图使用。
    public var last7Days: [DailyListen] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        var result: [DailyListen] = []
        for offset in stride(from: -6, through: 0, by: 1) {
            let date = cal.date(byAdding: .day, value: offset, to: today) ?? today
            let key = Self.dayFormatter.string(from: date)
            let secs = daily.first { $0.day == key }?.seconds ?? 0
            result.append(DailyListen(day: key, seconds: secs))
        }
        return result
    }

    public var weekSeconds: Double {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let weekAgo = cal.date(byAdding: .day, value: -6, to: today) ?? today
        var total = 0.0
        for d in daily {
            guard let date = Self.dayFormatter.date(from: d.day) else { continue }
            if date >= weekAgo { total += d.seconds }
        }
        return total
    }
}

// MARK: - 电台收藏（对齐 5.8.1 我的电台 / BroadcastDay）
public struct RadioStation: Codable, Identifiable, Hashable {
    public var id: String { episodeURL }
    public var title: String
    public var episodeURL: String
    public var sourceID: String
    public var coverURL: String
    public var bookTitle: String
    public var addedAt: Date

    public init(title: String = "", episodeURL: String = "", sourceID: String = "",
                coverURL: String = "", bookTitle: String = "", addedAt: Date = Date()) {
        self.title = title
        self.episodeURL = episodeURL
        self.sourceID = sourceID
        self.coverURL = coverURL
        self.bookTitle = bookTitle
        self.addedAt = addedAt
    }
}

@MainActor
public final class RadioStore: ObservableObject {
    public static let shared = RadioStore()
    @Published public private(set) var items: [RadioStation] = []
    private var fileURL: URL?

    private init() {}

    public func configure(dataDirectory: URL) {
        self.fileURL = dataDirectory.appendingPathComponent("radios.json")
        load()
    }

    private func load() {
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let list = try? JSONDecoder().decode([RadioStation].self, from: data) else { return }
        self.items = list
    }

    private func save() {
        guard let fileURL, let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    public func add(_ station: RadioStation) {
        guard !items.contains(where: { $0.id == station.id }) else { return }
        items.insert(station, at: 0)
        save()
    }

    public func remove(_ station: RadioStation) {
        items.removeAll { $0.id == station.id }
        save()
    }

    public func contains(_ episodeURL: String) -> Bool {
        items.contains { $0.episodeURL == episodeURL }
    }

    public func clearAll() { items = []; save() }
}

// MARK: - 本地音频文件（对齐 5.8.1 LocalFiles）
public struct LocalAudio: Codable, Identifiable, Hashable {
    public var id: String { fileName }
    public var title: String
    public var fileName: String
    public var addedAt: Date

    public init(title: String = "", fileName: String = "", addedAt: Date = Date()) {
        self.title = title; self.fileName = fileName; self.addedAt = addedAt
    }
}

@MainActor
public final class LocalFilesStore: ObservableObject {
    public static let shared = LocalFilesStore()
    @Published public private(set) var items: [LocalAudio] = []
    private var fileURL: URL?
    private var mediaDir: URL?

    private init() {}

    public func configure(dataDirectory: URL) {
        self.fileURL = dataDirectory.appendingPathComponent("localFiles.json")
        self.mediaDir = dataDirectory.appendingPathComponent("local_audio", isDirectory: true)
        try? FileManager.default.createDirectory(at: mediaDir!, withIntermediateDirectories: true)
        load()
    }

    private func load() {
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let list = try? JSONDecoder().decode([LocalAudio].self, from: data) else { return }
        self.items = list
    }

    private func save() {
        guard let fileURL, let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    /// 调用方负责 security scoped 访问。返回入库后的条目。
    @discardableResult
    public func importFile(from url: URL) -> LocalAudio? {
        guard let mediaDir else { return nil }
        let ext = (url.lastPathComponent as NSString).pathExtension.lowercased()
        let safeExt = ext.isEmpty ? "m4a" : ext
        let name = "\(Int(Date().timeIntervalSince1970)).\(safeExt)"
        let dest = mediaDir.appendingPathComponent(name)
        do {
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: url, to: dest)
            let item = LocalAudio(title: url.deletingPathExtension().lastPathComponent, fileName: name)
            items.insert(item, at: 0)
            save()
            return item
        } catch {
            return nil
        }
    }

    public func fileURL(for item: LocalAudio) -> URL? {
        mediaDir?.appendingPathComponent(item.fileName)
    }

    public func remove(_ item: LocalAudio) {
        if let u = fileURL(for: item) { try? FileManager.default.removeItem(at: u) }
        items.removeAll { $0.id == item.id }
        save()
    }
}
