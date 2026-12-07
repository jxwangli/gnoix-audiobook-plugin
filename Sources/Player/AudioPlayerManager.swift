import Foundation
import AVFoundation
import Combine
import SwiftUI

/// 音频播放器：对齐 ssts 的后台播放、断点续播、倍速、定时关闭、跳过静音。
/// 【v1.3.0】播放层重写：音频先用 AudioFileCache 下载到本地文件，再用 AVPlayer 播 file:// 地址。
/// 彻底摆脱 AVPlayer 无法公开传 header / 本地代理不支持 Range 的两难（对齐官方 5.8.1 RangelessLoader）。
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

    private var player: AVPlayer?
    private var timeObserver: Any?
    private var sleepTimer: Timer?
    private var sleepResumeMinutes: Int = 0        // 【v1.7.0】定时结束后接着播：记住原定时时长
    private var sleepResumeEnabled: Bool = false   // 【v1.7.0】是否开启"定时结束后接着播"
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

    private var dataDirectory: URL?

    public func configure(dataDirectory: URL) {
        self.dataDirectory = dataDirectory
        AudioFileCache.shared.configure(dataDirectory: dataDirectory)
    }

    // MARK: - 播放控制

    public func play(url: String, title: String, headers: [String: String]? = nil,
                     itemID: String? = nil, episodeURL: String? = nil,
                     resumeAt: TimeInterval = 0, coverURL: String? = nil) {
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
        if let coverURL { self.currentCoverURL = coverURL }
        self.headers = headers
        self.currentItemID = itemID
        self.currentEpisodeURL = episodeURL ?? url
        self.lastObservedTime = 0
        self.isBuffering = true

        let ext = (url as NSString).pathExtension.lowercased()
        Task { [weak self] in
            guard let self else { return }
            let local = await AudioFileCache.shared.ensureLocalFile(
                url: url, headers: headers, ext: ext.isEmpty ? ".m4a" : "." + ext)
            await MainActor.run {
                guard gen == self.playGeneration else { return }   // 已被新的一集取代
                self.isBuffering = false
                guard let local else {
                    self.currentTitle = "音频加载失败：\(title)"
                    AudioFileCache.onLog?("[播放] 音频下载失败 \(title)")
                    return
                }
                self.startLocalPlayback(localURL: local, title: title, resumeAt: resumeAt)
            }
        }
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

        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        try? AVAudioSession.sharedInstance().setActive(true)

        statusObserver = item.observe(\.status) { [weak self] item, _ in
            guard let self else { return }
            if item.status == .readyToPlay {
                Task { @MainActor in
                    self.duration = item.duration.seconds.isFinite ? item.duration.seconds : 0
                    if resumeAt > 0 { await self.seek(to: resumeAt) }
                    newPlayer.play()
                    self.isPlaying = true
                }
            } else if item.status == .failed {
                Task { @MainActor in
                    self.currentTitle = "播放失败：\(title)"
                    AudioFileCache.onLog?("[播放] AVPlayerItem失败 \(item.error?.localizedDescription ?? "")")
                }
            }
        }

        self.lastObservedTime = 0
        timeObserver = newPlayer.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self] time in
            guard let self else { return }
            let t = time.seconds
            // 【v1.5.0】收听统计：只统计正向播放的增量（快进/拖动不计入）
            if t > self.lastObservedTime, t - self.lastObservedTime < 2 {
                ListenStatsStore.shared.add(seconds: t - self.lastObservedTime)
            }
            self.lastObservedTime = t
            self.currentTime = t
            if let itemID = self.currentItemID, let ep = self.currentEpisodeURL {
                LibraryStore.shared.setProgress(itemID: itemID, episodeURL: ep, seconds: t)
            }
        }

        NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.handleEnded() }
        }

        self.player = newPlayer
        self.currentTitle = title
        self.isPlaying = true
    }

    public func toggle() {
        guard let player else { return }
        if isPlaying { player.pause(); isPlaying = false }
        else { player.play(); isPlaying = true }
    }

    public func pause() { player?.pause(); isPlaying = false }

    public func stop() {
        playGeneration += 1
        if let timeObserver, let player { player.removeTimeObserver(timeObserver) }
        self.timeObserver = nil
        statusObserver?.invalidate()
        statusObserver = nil
        player?.pause()
        player = nil
        isPlaying = false
        isBuffering = false
        currentTime = 0
        duration = 0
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
        volume = min(max(newVolume, 0), 5)
        player?.volume = volume
    }

    // MARK: - 定时关闭

    /// 【v1.7.0】定时关闭；minutes=0 表示"本集播完暂停"；resume=开启定时结束后接着播
    public func setSleepTimer(minutes: Int, resume: Bool = false) {
        sleepTimer?.invalidate()
        sleepResumeEnabled = resume
        sleepResumeMinutes = minutes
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
        sleepTimerRemaining = minutes * 60
        sleepTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                guard var remaining = self.sleepTimerRemaining else { return }
                remaining -= 1
                if remaining <= 0 {
                    self.pause()
                    self.sleepTimer?.invalidate()
                    self.sleepTimer = nil
                    if self.sleepResumeEnabled && self.sleepResumeMinutes > 0 {
                        // 官方"定时结束后接着播"：暂停后自动续播，并按原时长重新定时
                        self.sleepTimerRemaining = nil
                        self.player?.play()
                        self.isPlaying = true
                        self.startSleepCountdown(minutes: self.sleepResumeMinutes)
                    } else {
                        self.sleepTimerRemaining = nil
                    }
                } else {
                    self.sleepTimerRemaining = remaining
                }
            }
        }
    }

    public func cancelSleepTimer() {
        sleepTimer?.invalidate(); sleepTimer = nil; sleepTimerRemaining = nil
        sleepResumeEnabled = false
    }

    private func handleEnded() {
        // 自动续播下一集由调用方（PlayerView）监听 currentURL 变化处理
        isPlaying = false
    }

    // MARK: - 进度保存

    public func saveProgress() {
        // LibraryStore 在播放时已逐帧保存，这里保留钩子供退出时 flush
    }

    deinit {
        sleepTimer?.invalidate()
    }
}
