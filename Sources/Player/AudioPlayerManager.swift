import Foundation
import AVFoundation
import Combine
import SwiftUI
import CoreMotion

/// 【v1.8.0】自动下一集描述：由模块注入的 provider 解析后交给播放器播放。
/// 之所以用闭包而非播放器直接依赖 SourceRegistry，是为了保持播放器与书源层的解耦，
/// 同时让「下一集」在书架、发现、搜索、选集等任意入口都能统一工作。
public struct AutoNextEpisode {
    public let url: String
    public let title: String
    public let headers: [String: String]?
    public let itemID: String
    public let episodeURL: String
    public let coverURL: String
    public let resumeAt: TimeInterval
    public let speed: Float
    public let sourceID: String

    public init(url: String, title: String, headers: [String: String]?,
                itemID: String, episodeURL: String, coverURL: String,
                resumeAt: TimeInterval, speed: Float, sourceID: String) {
        self.url = url
        self.title = title
        self.headers = headers
        self.itemID = itemID
        self.episodeURL = episodeURL
        self.coverURL = coverURL
        self.resumeAt = resumeAt
        self.speed = speed
        self.sourceID = sourceID
    }
}

/// 音频播放器：对齐 ssts 的后台播放、断点续播、倍速、定时关闭、跳过静音。
/// 【v1.3.0】播放层重写：音频先用 AudioFileCache 下载到本地文件，再用 AVPlayer 播 file:// 地址。
/// 彻底摆脱 AVPlayer 无法公开传 header / 本地代理不支持 Range 的两难（对齐官方 5.8.1 RangelessLoader）。
/// 【v1.8.0】补齐官方播放控制：自动播放下一集 / 手动下一集 / 片头片尾跳过 / 续播回退 /
///           默认定时 / 跳过静音，全部与设置、单书设置真实联动。
@MainActor
public final class AudioPlayerManager: NSObject, ObservableObject {

    public static let shared = AudioPlayerManager()

    @Published public private(set) var isPlaying = false
    @Published public private(set) var isBuffering = false
    @Published public var isPlayerExpanded = false      // 全屏播放页是否展开（MiniPlayer 点击触发）
    @Published public var currentTitle = ""
    @Published public var currentURL = ""
    @Published public var currentCoverURL = ""          // 当前播放书的封面（MiniPlayer 显示）
    @Published public var duration: TimeInterval = 0
    @Published public var currentTime: TimeInterval = 0
    @Published public var rate: Float = 1.0
    @Published public var volume: Float = 1.0
    @Published public var headers: [String: String]? = nil
    @Published public private(set) var sleepTimerRemaining: Int? = nil

    /// 当前正在播放的分集页 URL（供 UI 判断"正在播放"）
    @Published public private(set) var currentEpisodeURL: String?

    /// 【v1.1.16】是否有迷你播放条可显示：真正播放 或 有播放记录待续播。
    /// 对齐 5.8.1：有播放记录时，打开应用第一界面（书架）底部即显示迷你条（暂停态）。
    @Published public private(set) var hasMiniTrack = false
    /// 【v1.1.16】当前书名（迷你条副标题「书名 | 演播者」首段）
    @Published public var currentBookTitle = ""
    /// 【v1.1.16】当前演播者/作者（迷你条副标题「书名 | 演播者」次段）
    @Published public var currentPresenter = ""
    /// 【v1.1.16】true=仅准备了最近播放的元数据、尚未真正加载音频（迷你条暂停态）
    @Published public private(set) var isPreparedOnly = false

    /// 【v1.8.0】下一集是否可用（供 UI 显示「下一集」按钮状态）
    @Published public private(set) var hasNextEpisode = false
    /// 【v1.8.0】当前集数位置（第 N / 共 M 集），供播放页显示
    @Published public private(set) var episodeIndex: Int = 0
    @Published public private(set) var episodeCount: Int = 0

    /// 【v1.8.0】自动/手动切换分集解析钩子（delta=+1 下一集，-1 上一集），由 AudioBookModule 注入。
    public var adjacentProvider: (@MainActor (_ itemID: String?, _ episodeURL: String?, _ delta: Int) async -> AutoNextEpisode?)?
    /// 【v1.8.0】当前集播放上下文（第几集/共几集），由 provider 播放下一集时回填，供 UI 显示
    public var episodeContextProvider: (@MainActor (_ itemID: String?, _ episodeURL: String?) -> (index: Int, count: Int, hasNext: Bool))?
    /// 【v1.4.0】封面兜底：播放时若外部未给封面 URL，按书架书名异步搜索真实封面（对齐官方 CoverScraper）。
    /// 根因：guoguo/念音系书源仅在搜索/分类页返回封面，bookDetail 与自动续播链路封面为空 → 播放页显示"第"字占位。
    public var coverFallbackProvider: (@MainActor (_ itemID: String?) async -> String)?
    /// 【v1.1.30】按用户要求移除「播放失败自动换源」：不再有 failoverProvider，
    /// 音频下载/解码失败时直接提示失败，不做跨源自动重试。
    /// 【v1.1.7】下一集预热：当前集开始播放后后台调用，预取下一集直链缓存，切集秒开。
    public var prewarmProvider: (@MainActor (_ itemID: String?, _ episodeURL: String?) async -> Void)?

    private var player: AVPlayer?
    private var timeObserver: Any?
    private var sleepTimer: Timer?
    private var sleepResumeMinutes: Int = 0        // 【v1.7.0】定时结束后接着播：记住原定时时长
    private var sleepResumeEnabled: Bool = false   // 【v1.7.0】是否开启"定时结束后接着播"
    // 【v1.1.28】定时结束前渐弱：最后 10 秒线性把音量降到 0（对齐 5.8.1「定时结束前渐弱」）
    private let sleepFadeSeconds = 10
    private var sleepFadeBaseVolume: Float? = nil  // 渐弱开始前的音量，用于恢复
    @Published public private(set) var currentItemID: String?
    /// 【v1.6.0】从 itemID（sourceID||bookUrl）解析出源 ID，供封面防盗链使用
    public var currentSourceID: String {
        guard let id = currentItemID, let sep = id.range(of: "||") else { return "" }
        return String(id[..<sep.lowerBound])
    }
    private var progressStore: (() -> Void)?
    private var statusObserver: NSKeyValueObservation?
    private var playGeneration = 0   // 防止快速切换剧集时的下载竞态
    private var lastObservedTime: TimeInterval = 0  // 收听统计增量基准
    private var lastNowPlayingUpdate: TimeInterval = 0  // 【v1.1.8】锁屏进度节流基准

    // 【v1.8.0】播放控制状态
    private var endedTriggered = false          // 本集是否已触发"播完"（片尾跳过与通知去重）
    private var pauseAtEnd = false              // 「本集播完暂停」定时器（minutes=0）
    private var silenceRanges: [(TimeInterval, TimeInterval)] = []  // 静音区间（跳过静音）
    private var silenceTask: Task<Void, Never>?
    private var nextObserverAdded = false

    private var dataDirectory: URL?
    // 【v1.1.28】导航播报闪避：其他 App 音频（导航）响起时临时压低音量，结束恢复
    private var duckedFromVolume: Float? = nil
    private var secondaryAudioObserver: NSObjectProtocol?
    // 【v1.1.28】摇一摇重新计时（对齐 5.8.1 ShakeDetector）
    private let motionManager = CMMotionManager()
    private var lastShakeTime: TimeInterval = 0
    // 【v1.1.33】系统音频中断（来电/闹钟）恢复播放：记录中断前是否在播，结束时据此恢复
    private var wasPlayingBeforeInterruption = false
    private var interruptionObserver: NSObjectProtocol?

    public func configure(dataDirectory: URL) {
        self.dataDirectory = dataDirectory
        AudioFileCache.shared.configure(dataDirectory: dataDirectory)
        if !nextObserverAdded {
            nextObserverAdded = true
            // 【v1.8.0】迷你播放器「下一集」按钮：全局统一处理（不再依赖某个详情页监听）
            NotificationCenter.default.addObserver(forName: .audiobookNextEpisode, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.playNextManually() }
            }
            // 【v1.1.8】后台播放：媒体键回调 + 切后台保活
            let bg = BackgroundAudioController.shared
            // 【v1.1.34】锁屏「播放/暂停」命令走明确的强播放/强暂停：
            // 音频中断后系统可能把 AVPlayer 暂停但 isPlaying 仍为 true，若锁屏点播放仍走 toggle，
            // 会因误判为"在播"而执行暂停（用户表现为"锁屏点播放跳掉、要切回前台才能播"）。
            bg.onToggle = { [weak self] in self?.toggle() }
            bg.onPlay = { [weak self] in self?.ensurePlaying() }
            bg.onPause = { [weak self] in self?.ensurePaused() }
            bg.onNext = { [weak self] in Task { @MainActor in await self?.playAdjacent(delta: 1) } }
            bg.onPrevious = { [weak self] in Task { @MainActor in await self?.playAdjacent(delta: -1) } }
            bg.onSkipForward = { [weak self] sec in Task { @MainActor in await self?.skip(sec) } }
            bg.onSkipBackward = { [weak self] sec in Task { @MainActor in await self?.skip(-sec) } }
            NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.isPlaying else { return }
                    BackgroundAudioController.shared.beginBackgroundTaskIfNeeded()
                }
            }
            NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    BackgroundAudioController.shared.endBackgroundTask()
                    // 【v1.1.34】兜底：App 被别的音频 App 抢占期间若被系统挂起，interruption .ended 可能丢失
                    // （真机日志只有"中断开始"无"恢复"）。回到前台时若仍有未消费的"中断前在播"意图
                    // 且当前未在播，则激活会话恢复，避免"必须手动切前台再点播放"。
                    guard let self, self.wasPlayingBeforeInterruption, !self.isPlaying else { return }
                    self.wasPlayingBeforeInterruption = false
                    self.ensurePlaying()
                }
            }
            // 【v1.1.28】导航播报闪避：系统 secondary audio hint 变化时压低/恢复音量
            if secondaryAudioObserver == nil {
                secondaryAudioObserver = NotificationCenter.default.addObserver(
                    forName: AVAudioSession.silenceSecondaryAudioHintNotification,
                    object: nil, queue: .main) { [weak self] note in
                        Task { @MainActor in self?.handleSecondaryAudioHint(note) }
                    }
            }
            // 【v1.1.33】系统音频中断（来电/闹钟）：结束时自动恢复播放（对齐音乐插件）
            if interruptionObserver == nil {
                interruptionObserver = NotificationCenter.default.addObserver(
                    forName: AVAudioSession.interruptionNotification,
                    object: AVAudioSession.sharedInstance(), queue: .main) { [weak self] note in
                        Task { @MainActor in self?.handleAudioInterruption(note) }
                    }
            }
            // 【v1.1.28】摇一摇重新计时：加速度计检测摇晃（未开启开关时不启动，省电）
            startShakeDetectionIfNeeded()
        }
    }

    /// 【v1.1.34】系统音频中断处理重写（对齐音乐插件 audioPlayerEndInterruption:withOptions:
    /// 与小说插件 handleInterruptionWithNotification:/onInterruptionEnded）：
    /// 来电/闹钟/别的App前台抢占音频 都会挂起本 App 会话并系统级暂停 AVPlayer。
    /// 修复四点上一次未覆盖的问题：
    ///  1) 不再用 shouldResume 作为恢复门槛——别的 App 前台抢占时系统常给 shouldResume=false，
    ///     若据此拒绝恢复就永远不续播（用户日志只有"中断开始"、无"恢复"正是此因）。改为只要中断前在播就恢复。
    ///  2) began 时同步 isPlaying=false 并把锁屏速率置 0，否则锁屏仍显示"播放中"，
    ///     点播放走 toggle 会误判为在播而暂停（"锁屏点播放跳掉"）。
    ///  3) 多次 began 用 OR 累积，避免第二次 began（日志出现两次）把标志覆盖成 false。
    ///  4) ended 恢复时重建会话+重新注册媒体键+重写完整锁屏信息+申请后台时间；
    ///     若中断发生在切集下载阶段导致 player 为 nil，则按 currentURL 重新起播。
    private func handleAudioInterruption(_ note: Notification) {
        guard let info = note.userInfo,
              let typeNum = info[AVAudioSessionInterruptionTypeKey] as? NSNumber else { return }
        let type = AVAudioSession.InterruptionType(rawValue: typeNum.uintValue)
        switch type {
        case .began:
            // 【v1.1.34】OR 累积：系统可能连发多次 began（真机日志出现两次），
            // 直接赋值会把第一次的 true 覆盖成第二次的 false。
            if isPlaying { wasPlayingBeforeInterruption = true }
            // 同步状态：系统中断会暂停 AVPlayer，但不会改我们的 isPlaying；
            // 不置 false 会导致锁屏显示播放中、点播放反而暂停。
            if isPlaying {
                isPlaying = false
                BackgroundAudioController.shared.updateProgress(
                    elapsed: currentTime, duration: duration, isPlaying: false)
            }
            AudioFileCache.onLog?("[中断] 音频会话中断开始，中断前播放=\(wasPlayingBeforeInterruption)")
        case .ended:
            let optionNum = info[AVAudioSessionInterruptionOptionKey] as? NSNumber
            let shouldResume = AVAudioSession.InterruptionOptions(rawValue: optionNum?.uintValue ?? 0)
                .contains(.shouldResume)
            // 中断令会话失活：先重设类别并激活，否则任何 play 都是无声的
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .default)
            try? session.setActive(true, options: [])
            let shouldRestore = wasPlayingBeforeInterruption
            wasPlayingBeforeInterruption = false
            guard shouldRestore else {
                AudioFileCache.onLog?("[中断] 中断结束，中断前未在播放，保持暂停")
                return
            }
            // 【v1.1.34】关键：不再因 shouldResume=false 拒绝恢复。别的 App 抢占结束、
            // 来电挂断都属于"中断前在播"，一律恢复（音乐插件正是无条件续播）。
            Task { @MainActor [weak self] in
                guard let self, self.hasMiniTrack, !self.currentURL.isEmpty else { return }
                let bg = BackgroundAudioController.shared
                bg.activateAudioSessionIfNeeded()
                bg.registerRemoteCommandsIfNeeded()
                bg.beginBackgroundTaskIfNeeded()
                if let player = self.player {
                    player.play()
                    player.rate = self.rate
                    self.isPlaying = true
                    self.restoreNowPlayingAfterInterruption()
                    AudioFileCache.onLog?("[中断] 中断结束，已恢复播放（shouldResume=\(shouldResume)，中断前在播→无条件恢复）")
                } else {
                    // 中断发生在切集下载/缓冲阶段：player 尚未创建，按当前集重新起播并从记录进度续播
                    let title = self.currentTitle.hasPrefix("缓冲中") ? (self.currentBookTitle.isEmpty ? "正在播放" : self.currentBookTitle) : self.currentTitle
                    AudioFileCache.onLog?("[中断] 中断结束，player 未就绪，按当前集重新起播 \(title)")
                    self.play(url: self.currentURL, title: title, headers: self.headers,
                              itemID: self.currentItemID, episodeURL: self.currentEpisodeURL,
                              resumeAt: self.currentTime, coverURL: self.currentCoverURL)
                }
            }
        @unknown default:
            break
        }
    }

    /// 【v1.1.34】中断恢复后重建完整锁屏信息（updateProgress 在 nowPlayingInfo 被系统清空时不会重建），
    /// 并显式写回播放速率，确保锁屏/控制中心从"暂停"回到"播放"。
    private func restoreNowPlayingAfterInterruption() {
        let bg = BackgroundAudioController.shared
        bg.updateNowPlaying(
            title: currentTitle, artist: currentPresenter.isEmpty ? nil : currentPresenter, album: nil,
            duration: duration, elapsed: currentTime, isPlaying: true,
            coverURL: currentCoverURL.isEmpty ? nil : currentCoverURL, headers: headers)
        bg.updateProgress(elapsed: currentTime, duration: duration, isPlaying: true)
    }

    /// 【v1.1.34】锁屏/耳机「播放」键专用：无论当前 isPlaying 状态如何，都确保进入播放。
    /// 中断后会话可能失活、AVPlayer 被系统暂停但 isPlaying 未同步，toggle 会误判；
    /// 此方法先激活会话再强制 play，是"锁屏点播放"的稳定路径。
    public func ensurePlaying() {
        if isPreparedOnly { resumeFromPrepared(); return }
        guard let player, !currentURL.isEmpty else { return }
        BackgroundAudioController.shared.activateAudioSessionIfNeeded()
        BackgroundAudioController.shared.registerRemoteCommandsIfNeeded()
        if !isPlaying {
            player.play()
            player.rate = rate
            isPlaying = true
        }
        restoreNowPlayingAfterInterruption()
        AudioFileCache.onLog?("[媒体键] 播放键→ensurePlaying（会话已激活，isPlaying=\(isPlaying)）")
    }

    /// 【v1.1.34】锁屏/耳机「暂停」键专用：明确暂停，避免走 toggle 时的状态歧义。
    public func ensurePaused() {
        guard let player, isPlaying else { return }
        player.pause()
        isPlaying = false
        BackgroundAudioController.shared.updateProgress(elapsed: currentTime, duration: duration, isPlaying: false)
    }

    /// 【v1.1.28】摇一摇检测：加速度突变超过阈值即视为一次摇晃，触发定时重新计时。
    /// 开关关闭或硬件不支持时自动降级（不启动传感器，零开销）。
    private func startShakeDetectionIfNeeded() {
        guard AppSettingsStore.shared.shakeToResetTimer,
              motionManager.isAccelerometerAvailable,
              !motionManager.isAccelerometerActive else { return }
        motionManager.accelerometerUpdateInterval = 0.1
        motionManager.startAccelerometerUpdates(to: .main) { [weak self] data, _ in
            guard let self, let acc = data?.acceleration else { return }
            let magnitude = sqrt(acc.x * acc.x + acc.y * acc.y + acc.z * acc.z)
            guard magnitude > 2.3 else { return }
            // guard let self 已把 self 解包为非可选，这里用 self. 而非 self?.
            Task { @MainActor in self.handleShake() }
        }
    }

    private func stopShakeDetection() {
        if motionManager.isAccelerometerActive { motionManager.stopAccelerometerUpdates() }
    }

    /// 摇一摇：定时关闭正在计时则按原时长重新计时（对齐官方「摇一摇重新计时」）
    private func handleShake() {
        let now = Date().timeIntervalSince1970
        guard now - lastShakeTime > 1.2 else { return }  // 防抖：1.2 秒内只算一次
        lastShakeTime = now
        guard AppSettingsStore.shared.shakeToResetTimer, sleepTimerRemaining != nil,
              sleepResumeMinutes > 0, isPlaying else { return }
        setSleepTimer(minutes: sleepResumeMinutes, resume: sleepResumeEnabled)
        AudioFileCache.onLog?("[摇一摇] 定时已重新计时 \(sleepResumeMinutes) 分钟")
    }

    /// 设置页开关变化后调用：动态启停加速度计
    public func refreshShakeDetection() {
        if AppSettingsStore.shared.shakeToResetTimer {
            startShakeDetectionIfNeeded()
        } else {
            stopShakeDetection()
        }
    }

    /// 【v1.1.28】导航播报等系统提示音响起时压低音量，结束后恢复。
    /// 用 AVAudioSessionSilenceSecondaryAudioHint 判断：begin=他人开始播，end=结束。
    private func handleSecondaryAudioHint(_ note: Notification) {
        guard AppSettingsStore.shared.duckOnNavigation else {
            unduckForNavigation()   // 开关关闭时确保恢复
            return
        }
        // userInfo 值为 NSNumber：1=begin(他人开始播)，2=end(结束)，0=none。
        // 直接用数值判断，避免 SilenceSecondaryAudioHintType 初始化在不同 SDK 下 failable 行为差异。
        guard let num = note.userInfo?[AVAudioSessionSilenceSecondaryAudioHintTypeKey] as? NSNumber else { return }
        let hintValue = num.uintValue
        if hintValue == 1 {
            guard duckedFromVolume == nil else { return }  // 已压低，避免重复
            duckedFromVolume = volume
            player?.volume = volume * 0.25
        } else if hintValue == 2 {
            unduckForNavigation()
        }
    }

    private func unduckForNavigation() {
        if let base = duckedFromVolume {
            volume = base
            player?.volume = base
            duckedFromVolume = nil
        }
    }

    // MARK: - 播放控制

    public func play(url: String, title: String, headers: [String: String]? = nil,
                     itemID: String? = nil, episodeURL: String? = nil,
                     resumeAt: TimeInterval = 0, coverURL: String? = nil) {
        // 【v1.1.30】移除自动换源后不再需要 isFailoverRetry 标记与内部重载，逻辑合入本方法。
        // 同一集续播不重载
        if url == currentURL, let player, resumeAt == 0, !isBuffering {
            player.play()
            isPlaying = true
            return
        }
        stop()   // stop() 内已递增 playGeneration，使在途下载失效
        let gen = playGeneration

        self.currentURL = url
        self.currentTitle = "缓冲中… \(title)"
        if let coverURL, !coverURL.isEmpty {
            self.currentCoverURL = coverURL
        } else if let itemID, itemID != self.currentItemID {
            // 换书且无封面：先清空上一本封面，避免串图；随后异步兜底搜索
            self.currentCoverURL = ""
        }
        self.headers = headers
        self.currentItemID = itemID
        self.currentEpisodeURL = episodeURL ?? url
        self.lastObservedTime = 0
        self.isBuffering = true
        self.endedTriggered = false
        self.isPreparedOnly = false
        self.hasMiniTrack = true
        // 【v1.1.16】填写迷你条副标题「书名 | 演播者」：从书架按 itemID 取元数据
        if let iid = itemID, let libItem = LibraryStore.shared.items.first(where: { $0.id == iid }) {
            self.currentBookTitle = libItem.book.title
            let presenter = libItem.book.artist.isEmpty ? libItem.book.author : libItem.book.artist
            self.currentPresenter = presenter
        }

        // 【v1.4.0】封面兜底：无封面时按书架书名异步搜索真实封面，回写 currentCoverURL。
        // 只在本次 play 的 URL 仍是当前 URL 时应用，避免快速切集串图。
        if self.currentCoverURL.isEmpty, let provider = self.coverFallbackProvider, let itemID {
            Task { @MainActor [weak self] in
                let found = await provider(itemID)
                guard let self, self.currentItemID == itemID, !found.isEmpty, self.currentCoverURL.isEmpty else { return }
                self.currentCoverURL = found
                LibraryStore.shared.updateCover(itemID: itemID, coverURL: found)
            }
        }

        // 【v1.1.32】重听已听完的分集：播完后进度停在末尾，若仍按历史进度续播会
        // seek 到结尾立即触发播完跳走（用户表现为"已听完的音频选过去听不了"）。
        // 识别为已听完则清除旧进度/标记，从头播放；不影响未听完分集的正常断点续播。
        var baseResume = resumeAt
        if let iid = itemID, let ep = episodeURL,
           LibraryStore.shared.isEpisodeFinished(itemID: iid, episodeURL: ep) {
            LibraryStore.shared.restartEpisode(itemID: iid, episodeURL: ep)
            baseResume = 0
        }
        // 【v1.8.0】续播往回退：在设置中配置的秒数，让断点前几秒重新听
        let rewind = Double(max(0, AppSettingsStore.shared.resumeRewind))
        let effectiveResume = max(0, baseResume - rewind)

        // 【v1.8.0】默认定时：设置里配置了「默认定时」则开播即计时
        if AppSettingsStore.shared.sleepMinutes > 0, sleepTimerRemaining == nil {
            setSleepTimer(minutes: AppSettingsStore.shared.sleepMinutes,
                          resume: AppSettingsStore.shared.sleepResume)
        }

        // 【v1.8.0】回填第几集/下一集状态
        if let ctx = episodeContextProvider?(itemID, self.currentEpisodeURL) {
            self.episodeIndex = ctx.index
            self.episodeCount = ctx.count
            self.hasNextEpisode = ctx.hasNext
        }

        let ext = (url as NSString).pathExtension.lowercased()
        Task { [weak self] in
            guard let self else { return }
            let local = await AudioFileCache.shared.ensureLocalFile(
                url: url, headers: headers, ext: ext.isEmpty ? ".m4a" : "." + ext)
            await MainActor.run {
                guard gen == self.playGeneration else { return }   // 已被新的一集取代
                self.isBuffering = false
                guard let local else {
                    AudioFileCache.onLog?("[播放] 音频下载失败 \(title)")
                    // 【v1.1.30】按用户要求移除「播放失败自动换源」：下载失败直接提示，
                    // 不再尝试跨音源重试。用户可手动切集/切源后再播。
                    self.currentTitle = "音频加载失败：\(title)"
                    return
                }
                self.startLocalPlayback(localURL: local, title: title, resumeAt: effectiveResume)
                // 【v1.1.8】后台播放：激活会话 + 注册媒体键 + 刷新锁屏信息 + 申请后台时间
                self.setupBackgroundPlayback(title: title)
                // 【v1.1.7】下一集预热：当前集起播后后台预取下一集直链，切集秒开。
                if let prewarm = self.prewarmProvider {
                    Task { @MainActor [weak self] in
                        guard let self, self.currentURL == url else { return }
                        await prewarm(itemID, episodeURL)
                    }
                }
            }
        }
    }

    /// 【v1.1.8】起播后统一处理后台播放能力：激活会话、注册媒体键、刷新锁屏、申请后台时间。
    private func setupBackgroundPlayback(title: String) {
        let bg = BackgroundAudioController.shared
        bg.activateAudioSessionIfNeeded()
        bg.registerRemoteCommandsIfNeeded()
        bg.beginBackgroundTaskIfNeeded()
        // 本地文件已由 startLocalPlayback 的 ready 回调写过完整锁屏信息，这里补一次确保速率/进度正确
        bg.updateProgress(elapsed: currentTime, duration: duration, isPlaying: true)
        AudioFileCache.onLog?("[后台播放] 已激活 .playback 会话 + 锁屏信息 + 媒体键")
    }

    /// 【v1.5.0】直接播放本地音频文件（对齐 5.8.1 本地文件功能）
    public func playLocalFile(_ fileURL: URL, title: String) {
        stop()
        let gen = playGeneration
        currentURL = fileURL.path
        currentTitle = title
        currentItemID = nil
        currentEpisodeURL = fileURL.path
        isBuffering = false
        endedTriggered = false
        startLocalPlayback(localURL: fileURL, title: title, resumeAt: 0)
        _ = gen
    }

    /// 用本地文件创建播放器（无需任何请求头，AVPlayer 直接读 file://）
    private func startLocalPlayback(localURL: URL, title: String, resumeAt: TimeInterval) {
        let asset = AVURLAsset(url: localURL)
        let item = AVPlayerItem(asset: asset)
        let newPlayer = AVPlayer(playerItem: item)
        newPlayer.rate = rate
        newPlayer.volume = volume

        // 【v1.1.8】后台播放：统一由控制器激活 .playback 会话（对齐官方 activateAudioSessionIfNeeded）
        BackgroundAudioController.shared.activateAudioSessionIfNeeded()

        // 【v1.8.0】计算生效的片头/片尾跳过（单书设置优先，否则跟随全局）
        let intro = effectiveSkipSeconds(kind: "intro")
        let outro = effectiveSkipSeconds(kind: "outro")

        statusObserver = item.observe(\.status) { [weak self] item, _ in
            guard let self else { return }
            if item.status == .readyToPlay {
                Task { @MainActor in
                    self.duration = item.duration.seconds.isFinite ? item.duration.seconds : 0
                    // 片头跳过：只在开头生效；续播位置已越过片头则不再跳
                    var target = resumeAt
                    if target < intro { target = intro }
                    if target > 0 { await self.seek(to: target) }
                    newPlayer.play()
                    self.isPlaying = true
                    // 【v1.1.8】锁屏/控制中心信息（时长在 ready 后才准确）
                    BackgroundAudioController.shared.updateNowPlaying(
                        title: self.currentTitle.hasPrefix("缓冲中") ? title : self.currentTitle,
                        artist: nil, album: nil,
                        duration: self.duration, elapsed: target,
                        isPlaying: true, coverURL: self.currentCoverURL.isEmpty ? nil : self.currentCoverURL,
                        headers: self.headers)
                }
            } else if item.status == .failed {
                Task { @MainActor in
                    self.currentTitle = "播放失败：\(title)"
                    AudioFileCache.onLog?("[播放] AVPlayerItem失败 \(item.error?.localizedDescription ?? "")")
                    // 【v1.1.7】记录当前源失败（用于健康统计/自动禁用）
                    let sid = self.currentSourceID
                    if !sid.isEmpty { SourceRegistry.shared.recordFailure(sourceID: sid, reason: "AVPlayer解码失败") }
                }
            }
        }

            self.lastObservedTime = 0
            self.lastNowPlayingUpdate = 0
            timeObserver = newPlayer.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self] time in
            guard let self else { return }
            let t = time.seconds
            // 【v1.8.0】收听统计：只统计正向播放的增量（快进/拖动不计入）
            if t > self.lastObservedTime, t - self.lastObservedTime < 2 {
                ListenStatsStore.shared.add(seconds: t - self.lastObservedTime)
            }
            self.lastObservedTime = t
            self.currentTime = t
            // 【v1.1.8】锁屏进度随播放推进（节流：每 0.5s 更新一次即可）
            if t - self.lastNowPlayingUpdate >= 0.5 || t < self.lastNowPlayingUpdate {
                self.lastNowPlayingUpdate = t
                BackgroundAudioController.shared.updateProgress(elapsed: t, duration: self.duration, isPlaying: self.isPlaying)
            }
            if let itemID = self.currentItemID, let ep = self.currentEpisodeURL {
                LibraryStore.shared.setProgress(itemID: itemID, episodeURL: ep, seconds: t)
            }
            // 【v1.8.0】片尾跳过：到达 duration - outro 时提前结束本集
            if outro > 0, self.duration > outro + 1, t >= self.duration - outro {
                Task { @MainActor in self.handleEnded() }
                return
            }
            // 【v1.8.0】跳过静音：当前时间落在静音区间则跳到区间末尾
            if AppSettingsStore.shared.skipSilence, !self.silenceRanges.isEmpty {
                for (s, e) in self.silenceRanges where t >= s && t < e {
                    Task { @MainActor in await self.seek(to: e + 0.05) }
                    break
                }
            }
        }

        NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.handleEnded() }
        }

        self.player = newPlayer
        self.currentTitle = title
        self.isPlaying = true

        // 【v1.8.0】跳过静音：异步分析本地文件静音段（失败不影响播放）
        if AppSettingsStore.shared.skipSilence {
            analyzeSilence(url: localURL)
        }
    }

    /// 【v1.8.0】片头/片尾秒数：单书设置（>=0）优先，否则跟随全局
    private func effectiveSkipSeconds(kind: String) -> TimeInterval {
        let global = kind == "intro" ? AppSettingsStore.shared.skipIntro : AppSettingsStore.shared.skipOutro
        var single = -1
        var remembered = -1
        if let itemID = currentItemID {
            let pref = BookPrefsStore.shared.pref(for: itemID)
            single = kind == "intro" ? pref.skipIntro : pref.skipOutro
            // 【v1.1.7】优先用「按剧集记住」的位置（在上一集点「设当前为片头/片尾」时标记）
            remembered = kind == "intro" ? pref.introMark : pref.outroFromEnd
        }
        let seconds = remembered >= 0 ? remembered : (single >= 0 ? single : global)
        return TimeInterval(max(0, seconds))
    }

    /// 【v1.8.0】跳跃静音：分块读取本地 PCM，找出连续低能量区间。
    private func analyzeSilence(url: URL) {
        silenceTask?.cancel()
        silenceRanges = []
        silenceTask = Task.detached(priority: .utility) { [weak self] in
            var found: [(TimeInterval, TimeInterval)] = []
            guard let file = try? AVAudioFile(forReading: url) else { return }
            let src = file.processingFormat
            guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                             sampleRate: src.sampleRate,
                                             channels: src.channelCount,
                                             interleaved: false),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Int(src.sampleRate))) else { return }
            var pos: AVAudioFramePosition = 0
            var silenceStart: TimeInterval? = nil
            // 最多分析 2 小时，避免超长音频占用过多 CPU
            let maxFrames = min(file.length, AVAudioFramePosition(Int(src.sampleRate) * 7200))
            while pos < maxFrames {
                if Task.isCancelled { return }
                buffer.frameLength = 0
                guard (try? file.read(into: buffer)) != nil, buffer.frameLength > 0 else { break }
                let frames = Int(buffer.frameLength)
                var sum: Float = 0
                // floatChannelData 是可选指针；[0] 在第 0 声道数据（新版 SDK 为非 Optional）
                if let channels = buffer.floatChannelData {
                    let ch = channels[0]
                    for i in 0..<frames { let x = ch[i]; sum += x * x }
                }
                let rms = sqrt(sum / Float(max(frames, 1)))
                let t = Double(pos) / format.sampleRate
                if rms < 0.01 {  // 约 -40dB 视作静音
                    if silenceStart == nil { silenceStart = t }
                } else if let s = silenceStart {
                    if t - s >= 1.5 { found.append((s, t)) }  // 连续静音 ≥1.5 秒才跳
                    silenceStart = nil
                }
                pos += AVAudioFramePosition(frames)
            }
            if let s = silenceStart {
                let total = Double(min(file.length, maxFrames)) / format.sampleRate
                if total - s >= 1.5 { found.append((s, total)) }
            }
            await MainActor.run {
                self?.silenceRanges = found
                if !found.isEmpty {
                    AudioFileCache.onLog?("[跳过静音] 检测到 \(found.count) 段静音")
                }
            }
        }
    }

    /// 【v1.1.16】从书架最近播放记录准备「待续播」迷你条（不真正加载音频，不激活播放会话）。
    /// 对齐 5.8.1：打开应用第一界面只要有播放记录，底部就显示迷你条（暂停态），点播放/迷你条才真正续播。
    /// - Returns: 是否成功准备出一条迷你记录
    @discardableResult
    public func prepareMiniPlayerFromRecent() -> Bool {
        guard currentURL.isEmpty,
              let item = LibraryStore.shared.recentlyPlayed.first,
              !item.lastPlayedEpisodeURL.isEmpty else { return false }
        let epURL = item.lastPlayedEpisodeURL
        let ep = item.episodes.first { $0.url == epURL }
        let pref = BookPrefsStore.shared.pref(for: item.id)
        self.currentTitle = ep?.title ?? item.book.title
        self.currentBookTitle = item.book.title
        let presenter = item.book.artist.isEmpty ? item.book.author : item.book.artist
        self.currentPresenter = presenter
        self.currentCoverURL = pref.coverOverride.isEmpty ? item.book.coverUrl : pref.coverOverride
        self.currentItemID = item.id
        self.currentEpisodeURL = epURL
        self.currentTime = LibraryStore.shared.progress(for: item.id, episodeURL: epURL)
        self.duration = 0
        self.isPlaying = false
        self.isPreparedOnly = true
        self.hasMiniTrack = true
        if let ctx = episodeContextProvider?(item.id, epURL) {
            self.episodeIndex = ctx.index
            self.episodeCount = ctx.count
            self.hasNextEpisode = ctx.hasNext
        }
        return true
    }

    /// 【v1.1.16】迷你条处于「待续播」态时点播放：按最近播放记录真正加载续播。
    /// 由 toggle / MiniPlayerView 点击统一调用，避免把暂停态误当成播放器已就绪。
    private func resumeFromPrepared() {
        guard isPreparedOnly,
              let itemID = currentItemID,
              let epURL = currentEpisodeURL,
              let item = LibraryStore.shared.items.first(where: { $0.id == itemID }),
              let source = SourceRegistry.shared.source(byID: item.sourceID) else { return }
        let pref = BookPrefsStore.shared.pref(for: itemID)
        let cover = pref.coverOverride.isEmpty ? item.book.coverUrl : pref.coverOverride
        let resume = LibraryStore.shared.progress(for: itemID, episodeURL: epURL)
        let title = item.episodes.first { $0.url == epURL }?.title ?? item.book.title
        Task { @MainActor [weak self] in
            guard let self else { return }
            let info = await Task.detached { source.engine.audioInfo(source, episodeUrl: epURL) }.value
            self.play(url: info.url, title: title, headers: info.headers,
                      itemID: itemID, episodeURL: epURL,
                      resumeAt: resume, coverURL: cover)
            if pref.speed > 0 { self.setRate(pref.speed) }
        }
    }

    public func toggle() {
        // 【v1.1.16】待续播迷你条：点播放即按记录续播（而非操作尚未创建的 AVPlayer）
        if isPreparedOnly { resumeFromPrepared(); return }
        guard let player else { return }
        if isPlaying { player.pause(); isPlaying = false }
        else {
            // 【v1.1.34】从暂停转播放前先激活会话：App 被别的音频 App 抢占/中断后会话可能失活，
            // 直接 play 无声。ensurePlaying 里已含此保护，这里覆盖 UI 内点击 toggle 的路径。
            BackgroundAudioController.shared.activateAudioSessionIfNeeded()
            player.play()
            isPlaying = true
        }
        // 【v1.1.8】同步锁屏播放/暂停状态与媒体键
        BackgroundAudioController.shared.updateProgress(elapsed: currentTime, duration: duration, isPlaying: isPlaying)
    }

    public func pause() {
        player?.pause()
        isPlaying = false
        // 【v1.1.8】同步锁屏播放速率
        BackgroundAudioController.shared.updateProgress(elapsed: currentTime, duration: duration, isPlaying: false)
        // 【v1.1.0】暂停即强制落盘进度，避免节流窗口内的最后几秒丢失
        LibraryStore.shared.flushProgress()
    }

    public func stop() {
        playGeneration += 1
        if let timeObserver, let player { player.removeTimeObserver(timeObserver) }
        self.timeObserver = nil
        statusObserver?.invalidate()
        statusObserver = nil
        silenceTask?.cancel()
        silenceTask = nil
        silenceRanges = []
        player?.pause()
        player = nil
        isPlaying = false
        isBuffering = false
        currentTime = 0
        duration = 0
        // 【v1.1.8】清空锁屏信息，释放后台任务
        BackgroundAudioController.shared.clearNowPlaying()
    }

    public func seek(to seconds: TimeInterval) async {
        guard let player else { return }
        let time = CMTime(seconds: seconds, preferredTimescale: 600)
        await player.seek(to: time)
    }

    public func skip(_ seconds: TimeInterval) async {
        await seek(to: max(0, min(currentTime + seconds, duration)))
    }

    public func setRate(_ newRate: Float) {
        rate = newRate
        player?.rate = newRate
    }

    public func setVolume(_ newVolume: Float) {
        // 【v1.1.28】用户手动调音量时清除导航 duck 基准，避免双重压低
        duckedFromVolume = nil
        volume = min(max(newVolume, 0), 5)
        player?.volume = volume
    }

    // MARK: - 【v1.8.0】下一集

    /// 手动点「下一集」：与自动续播共用同一解析链路
    public func playNextManually() {
        Task { @MainActor in await self.advance(delta: 1, auto: false) }
    }

    /// 【v1.8.0】播放相邻分集（delta=+1 下一集，-1 上一集）
    public func playAdjacent(delta: Int) async {
        await advance(delta: delta, auto: false)
    }

    private func advance(delta: Int, auto: Bool) async {
        guard let provider = adjacentProvider else {
            if auto { AudioFileCache.onLog?("[自动续播] 未配置分集解析器") }
            return
        }
        guard let next = await provider(currentItemID, currentEpisodeURL, delta) else {
            if auto { AudioFileCache.onLog?("[自动续播] 已是最后一集或没有下一集") }
            if delta > 0 { hasNextEpisode = false }
            return
        }
        play(url: next.url, title: next.title, headers: next.headers,
             itemID: next.itemID, episodeURL: next.episodeURL,
             resumeAt: next.resumeAt, coverURL: next.coverURL)
        if next.speed > 0 { setRate(next.speed) }
        AudioFileCache.onLog?("[自动续播] \(auto ? "自动" : "手动") \(delta > 0 ? "下一集" : "上一集") → \(next.title)")
    }

    // MARK: - 定时关闭

    /// 【v1.7.0】定时关闭；minutes=0 表示"本集播完暂停"；resume=开启定时结束后接着播
    public func setSleepTimer(minutes: Int, resume: Bool = false) {
        sleepTimer?.invalidate()
        restoreFadeVolume()   // 【v1.1.28】重设定时前先恢复上一次渐弱前的音量
        sleepResumeEnabled = resume
        sleepResumeMinutes = minutes
        pauseAtEnd = (minutes == 0)
        if minutes <= 0 {
            // 本集播完暂停：不启用倒计时，交由 handleEnded 处理
            sleepTimerRemaining = nil
            sleepTimer = nil
            return
        }
        startSleepCountdown(minutes: minutes)
    }

    private func startSleepCountdown(minutes: Int) {
        sleepTimer?.invalidate()
        restoreFadeVolume()   // 【v1.1.28】新一轮倒计时先把音量还原
        sleepTimerRemaining = minutes * 60
        sleepTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                guard var remaining = self.sleepTimerRemaining else { return }
                remaining -= 1
                // 【v1.1.28】定时结束前渐弱：最后 10 秒把音量线性降到 0
                if AppSettingsStore.shared.sleepFade, remaining > 0, remaining <= self.sleepFadeSeconds {
                    self.applyFade(remaining: remaining)
                }
                if remaining <= 0 {
                    self.pause()
                    self.sleepTimer?.invalidate()
                    self.sleepTimer = nil
                    if self.sleepResumeEnabled && self.sleepResumeMinutes > 0 {
                        // 官方"定时结束后接着播"：暂停后自动续播，并按原时长重新定时
                        self.restoreFadeVolume()
                        self.sleepTimerRemaining = nil
                        self.player?.play()
                        self.isPlaying = true
                        self.startSleepCountdown(minutes: self.sleepResumeMinutes)
                    } else {
                        self.restoreFadeVolume()
                        self.sleepTimerRemaining = nil
                    }
                } else {
                    self.sleepTimerRemaining = remaining
                }
            }
        }
    }

    /// 【v1.1.28】把音量按剩余秒数线性降低；首次进入渐弱区间时记住基准音量
    private func applyFade(remaining: Int) {
        if sleepFadeBaseVolume == nil { sleepFadeBaseVolume = volume }
        let base = sleepFadeBaseVolume ?? volume
        let ratio = Float(max(0, remaining)) / Float(sleepFadeSeconds)
        let target = max(0, base * ratio)
        player?.volume = target
    }

    /// 【v1.1.28】恢复渐弱前的音量
    private func restoreFadeVolume() {
        if let base = sleepFadeBaseVolume {
            volume = base
            player?.volume = base
            sleepFadeBaseVolume = nil
        }
    }

    public func cancelSleepTimer() {
        sleepTimer?.invalidate(); sleepTimer = nil; sleepTimerRemaining = nil
        sleepResumeEnabled = false
        pauseAtEnd = false
        restoreFadeVolume()   // 【v1.1.28】取消定时立即恢复音量
    }

    private func handleEnded() {
        guard !endedTriggered else { return }
        endedTriggered = true
        isPlaying = false
        // 【v1.1.11】播完/片尾跳过后标记本集已听完（对齐 5.8.1 目录「已听完」）
        if let itemID = currentItemID, let ep = currentEpisodeURL {
            LibraryStore.shared.markEpisodeFinished(itemID: itemID, episodeURL: ep)
        }
        // 「本集播完暂停」：不自动下一集
        if pauseAtEnd {
            pauseAtEnd = false
            return
        }
        // 【v1.8.0】自动播放下一集：真正接线（此前只有开关、无实现）
        guard AppSettingsStore.shared.autoPlayNext else {
            AudioFileCache.onLog?("[自动续播] 设置中已关闭，停在本集")
            return
        }
        Task { @MainActor in await self.advance(delta: 1, auto: true) }
    }

    // MARK: - 进度保存

    public func saveProgress() {
        // LibraryStore 在播放时已逐帧保存，这里保留钩子供退出时 flush
        ListenStatsStore.shared.flush()
    }

    deinit {
        sleepTimer?.invalidate()
        // 【v1.1.28】释放摇一摇传感器与 secondary audio 监听
        if motionManager.isAccelerometerActive { motionManager.stopAccelerometerUpdates() }
        if let obs = secondaryAudioObserver { NotificationCenter.default.removeObserver(obs) }
        // 【v1.1.33】释放系统音频中断监听
        if let obs = interruptionObserver { NotificationCenter.default.removeObserver(obs) }
    }
}
