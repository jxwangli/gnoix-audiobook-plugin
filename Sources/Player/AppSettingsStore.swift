import Foundation
import SwiftUI
import GnoixPluginKit

/// 【v1.4.0】插件设置存储：对齐 5.8.1 的 AppSettings。
/// 全部通过宿主 GnoixPreferencesProviding 持久化，key 统一加 audiobook. 前缀避免与其他模块冲突。
@MainActor
public final class AppSettingsStore: ObservableObject {

    public static let shared = AppSettingsStore()

    private var prefs: GnoixPreferencesProviding?
    private var storage: GnoixStorageProviding?
    private let prefix = "audiobook.set."

    // —— 播放 ——
    @Published public var defaultSpeed: Float = 1.0        // 默认倍速
    @Published public var autoPlayNext: Bool = true        // 自动播放下一集
    @Published public var autoPlayOnLaunch: Bool = false   // 打开应用自动播放
    @Published public var resumeRewind: Int = 0            // 续播往回退秒数
    @Published public var seekStep: Int = 15               // 快进步长
    @Published public var skipIntro: Int = 0               // 跳过片头秒数（0=不跳）
    @Published public var skipOutro: Int = 0               // 跳过片尾秒数
    @Published public var skipSilence: Bool = false        // 跳过静音
    @Published public var sleepMinutes: Int = 0            // 定时关闭（分钟，0=关闭）
    @Published public var sleepResume: Bool = false        // 【v1.7.0】定时结束后接着播（暂停后自动续播）
    @Published public var sleepFade: Bool = false          // 【v1.1.28】定时结束前渐弱（对齐 5.8.1「定时结束前渐弱」）
    @Published public var duckOnNavigation: Bool = false   // 【v1.1.28】导航播报等响起时压低音量（对齐 5.8.1 导航闪避）
    @Published public var shakeToResetTimer: Bool = false  // 【v1.1.28】摇一摇重新计时（对齐 5.8.1 ShakeDetector）
    @Published public var cacheLimitMB: Int = 0            // 【v1.7.0】缓存上限（MB，0=不限）

    // —— 搜索 ——
    @Published public var searchConcurrency: Int = 4       // 同时搜索的源数量
    @Published public var searchTimeout: Int = 12          // 搜索超时（秒）
    @Published public var searchHistory: [String] = []     // 搜索历史

    // —— 外观 ——
    @Published public var accentHex: String = ""           // 空=跟随宿主主题
    @Published public var colorScheme: Int = 0             // 0=跟随系统 1=浅色 2=深色
    @Published public var playerSkin: Int = 0              // 【v1.1.7】播放页皮肤 0=封面光晕 1=深空 2=暖阳 3=墨绿

    private init() {}

    public func configure(preferences: GnoixPreferencesProviding, storage: GnoixStorageProviding? = nil) {
        self.prefs = preferences
        self.storage = storage
        load()
    }

    /// 缓存占用（MB）
    public var cacheUsageMB: Double {
        guard let storage else { return 0 }
        return Double(storage.currentUsageBytes()) / 1024.0 / 1024.0
    }

    /// 清理缓存（含下载的音频文件）
    public func clearCache() throws {
        try storage?.clearCache()
    }

    private func str(_ key: String) -> String? { prefs?.string(forKey: prefix + key) }
    private func num(_ key: String) -> Int { prefs?.integer(forKey: prefix + key) ?? 0 }
    private func flag(_ key: String) -> Bool { prefs?.bool(forKey: prefix + key) ?? false }
    private func set(_ value: Any?, _ key: String) { prefs?.set(value, forKey: prefix + key) }

    private func load() {
        // 倍速用整数存储（实际值 = 存储值/100），避免 object(forKey:) 浮点类型不确定
        let sp = num("speed")
        defaultSpeed = sp > 0 ? Float(sp) / 100.0 : 1.0
        if defaultSpeed < 0.5 || defaultSpeed > 3.0 { defaultSpeed = 1.0 }
        autoPlayNext = prefs?.object(forKey: prefix + "autoNext") == nil ? true : flag("autoNext")
        autoPlayOnLaunch = flag("autoLaunch")
        resumeRewind = num("rewind")
        seekStep = num("seek"); if seekStep <= 0 { seekStep = 15 }
        skipIntro = num("intro")
        skipOutro = num("outro")
        skipSilence = flag("silence")
        sleepMinutes = num("sleep")
        sleepResume = flag("sleepResume")
        sleepFade = flag("sleepFade")
        duckOnNavigation = flag("duckNav")
        shakeToResetTimer = flag("shakeReset")
        cacheLimitMB = num("cacheLimit")
        searchConcurrency = num("concur"); if searchConcurrency <= 0 { searchConcurrency = 4 }
        searchTimeout = num("timeout"); if searchTimeout <= 0 { searchTimeout = 12 }
        accentHex = str("accent") ?? ""
        colorScheme = num("scheme")
        playerSkin = num("skin")
        if let raw = str("history"), !raw.isEmpty { searchHistory = raw.components(separatedBy: "\u{1F}").filter { !$0.isEmpty } }
    }

    // 每个 setter 立即落盘
    public func setSpeed(_ v: Float) { defaultSpeed = v; set(Int(v * 100), "speed") }
    public func setAutoNext(_ v: Bool) { autoPlayNext = v; set(v, "autoNext") }
    public func setAutoLaunch(_ v: Bool) { autoPlayOnLaunch = v; set(v, "autoLaunch") }
    public func setRewind(_ v: Int) { resumeRewind = v; set(v, "rewind") }
    public func setSeekStep(_ v: Int) { seekStep = v; set(v, "seek") }
    public func setSkipIntro(_ v: Int) { skipIntro = v; set(v, "intro") }
    public func setSkipOutro(_ v: Int) { skipOutro = v; set(v, "outro") }
    public func setSkipSilence(_ v: Bool) { skipSilence = v; set(v, "silence") }
    public func setSleep(_ v: Int) { sleepMinutes = v; set(v, "sleep") }
    public func setSleepResume(_ v: Bool) { sleepResume = v; set(v, "sleepResume") }
    public func setSleepFade(_ v: Bool) { sleepFade = v; set(v, "sleepFade") }
    public func setDuckOnNavigation(_ v: Bool) { duckOnNavigation = v; set(v, "duckNav") }
    public func setShakeToResetTimer(_ v: Bool) { shakeToResetTimer = v; set(v, "shakeReset") }
    public func setCacheLimit(_ v: Int) {
        cacheLimitMB = v; set(v, "cacheLimit")
        AudioFileCache.limitBytes = v > 0 ? Int64(v) * 1024 * 1024 : 0
    }
    public func setConcurrency(_ v: Int) { searchConcurrency = v; set(v, "concur") }
    public func setTimeout(_ v: Int) { searchTimeout = v; set(v, "timeout") }
    public func setAccent(_ hex: String) { accentHex = hex; set(hex, "accent") }
    public func setColorScheme(_ v: Int) { colorScheme = v; set(v, "scheme") }
    public func setPlayerSkin(_ v: Int) { playerSkin = v; set(v, "skin") }

    public func addHistory(_ keyword: String) {
        let k = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { return }
        searchHistory.removeAll { $0 == k }
        searchHistory.insert(k, at: 0)
        if searchHistory.count > 20 { searchHistory = Array(searchHistory.prefix(20)) }
        set(searchHistory.joined(separator: "\u{1F}"), "history")
    }
    public func clearHistory() { searchHistory = []; set("", "history") }
}
