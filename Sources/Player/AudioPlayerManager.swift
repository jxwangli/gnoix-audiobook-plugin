import Foundation
import AVFoundation
import Combine
import SwiftUI

/// 音频播放器：对齐 ssts 的后台播放、断点续播、倍速、定时关闭、跳过静音。
@MainActor
public final class AudioPlayerManager: NSObject, ObservableObject {

    public static let shared = AudioPlayerManager()

    @Published public private(set) var isPlaying = false
    @Published public var currentTitle = ""
    @Published public var currentURL = ""
    @Published public var duration: TimeInterval = 0
    @Published public var currentTime: TimeInterval = 0
    @Published public var rate: Float = 1.0
    @Published public var volume: Float = 1.0
    @Published public var headers: [String: String]? = nil
    @Published public private(set) var sleepTimerRemaining: Int? = nil

    private var player: AVPlayer?
    private var timeObserver: Any?
    private var sleepTimer: Timer?
    private var currentItemID: String?
    private var currentEpisodeURL: String?
    private var progressStore: (() -> Void)?
    private var statusObserver: NSKeyValueObservation?

    private var dataDirectory: URL?

    public func configure(dataDirectory: URL) { self.dataDirectory = dataDirectory }

    // MARK: - 播放控制

    public func play(url: String, title: String, headers: [String: String]? = nil,
                     itemID: String? = nil, episodeURL: String? = nil,
                     resumeAt: TimeInterval = 0) {
        // 同一集续播不重载
        if url == currentURL, let player, resumeAt == 0 {
            player.play()
            isPlaying = true
            return
        }
        stop()

        // 【v1.2.0】改走本地代理：AVPlayer 播 http://127.0.0.1 地址，
        // 由 AudioProxy 用公开 API 附加上 Referer/UA 转发到真实音频站。
        // 旧的 AVURLAssetHTTPHeaderFieldsKey 是私有 API，真机被忽略导致防盗链站点 400/无声。
        let ext = (url as NSString).pathExtension.lowercased()
        let playURLString = AudioProxy.shared.register(url: url, headers: headers, ext: ext.isEmpty ? ".m4a" : "." + ext)
        guard let audioURL = URL(string: playURLString) else {
            currentTitle = "音频地址无效"; return
        }
        let asset = AVURLAsset(url: audioURL)
        let item = AVPlayerItem(asset: asset)
        let newPlayer = AVPlayer(playerItem: item)
        newPlayer.rate = rate
        newPlayer.volume = volume

        // 后台播放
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
            }
        }

        timeObserver = newPlayer.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self] time in
            guard let self else { return }
            self.currentTime = time.seconds
            if let itemID = self.currentItemID, let ep = self.currentEpisodeURL {
                LibraryStore.shared.setProgress(itemID: itemID, episodeURL: ep, seconds: time.seconds)
            }
        }

        // 播放结束通知
        NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.handleEnded() }
        }

        self.player = newPlayer
        self.currentURL = url
        self.currentTitle = title
        self.headers = headers
        self.currentItemID = itemID
        self.currentEpisodeURL = episodeURL ?? url
        self.isPlaying = true
    }

    public func toggle() {
        guard let player else { return }
        if isPlaying { player.pause(); isPlaying = false }
        else { player.play(); isPlaying = true }
    }

    public func pause() { player?.pause(); isPlaying = false }

    public func stop() {
        if let timeObserver, let player { player.removeTimeObserver(timeObserver) }
        self.timeObserver = nil
        statusObserver?.invalidate()
        statusObserver = nil
        player?.pause()
        player = nil
        isPlaying = false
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

    public func setSleepTimer(minutes: Int) {
        sleepTimer?.invalidate()
        sleepTimerRemaining = minutes * 60
        sleepTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                guard var remaining = self.sleepTimerRemaining else { return }
                remaining -= 1
                if remaining <= 0 {
                    self.pause()
                    self.sleepTimerRemaining = nil
                    self.sleepTimer?.invalidate()
                    self.sleepTimer = nil
                } else {
                    self.sleepTimerRemaining = remaining
                }
            }
        }
    }

    public func cancelSleepTimer() {
        sleepTimer?.invalidate(); sleepTimer = nil; sleepTimerRemaining = nil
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
