import Foundation
import AVFoundation
import MediaPlayer
import UIKit

/// 【v1.1.8】后台播放控制器：对齐官方 MusicPlugin 的后台三件套。
/// 宿主 Info.plist 已声明 UIBackgroundModes=audio，插件侧需自行完成：
///  1. 激活 AVAudioSession(.playback) —— 独占音频、锁屏/后台可持续播放。
///  2. 切后台申请 backgroundTask —— 播放器切换/缓冲阶段争取额外时间，避免被系统挂起。
///  3. MPNowPlayingInfoCenter 锁屏信息 + MPRemoteCommandCenter 媒体键 —— 锁屏/控制中心/耳机线控。
/// 全部为插件侧能力，无需宿主改动。
@MainActor
final class BackgroundAudioController {
    static let shared = BackgroundAudioController()

    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var commandsRegistered = false
    private var lastCoverURL: String = ""

    /// 媒体键回调（由 AudioPlayerManager 注入，避免控制器依赖播放器单例造成循环引用）
    var onToggle: (() -> Void)?
    /// 【v1.1.34】锁屏播放/暂停键分流：中断后 isPlaying 可能与真实状态不同步，
    /// 用明确的 onPlay/onPause 避免 toggle 误判（点播放反而暂停）。
    var onPlay: (() -> Void)?
    var onPause: (() -> Void)?
    var onNext: (() -> Void)?
    var onPrevious: (() -> Void)?
    var onSkipForward: ((TimeInterval) -> Void)?
    var onSkipBackward: ((TimeInterval) -> Void)?

    private init() {}

    // MARK: - 1. 音频会话

    /// 播放前调用：确保 .playback 类别已激活（官方 activateAudioSessionIfNeeded 对齐）。
    /// options 不设 .mixWithOthers —— 独占音频，后台锁屏才稳定，也避免被宿主静音保活混音策略影响。
    func activateAudioSessionIfNeeded() {
        let session = AVAudioSession.sharedInstance()
        // 幂等：重复设置 category / 激活会话是安全的（对齐官方 activateAudioSessionIfNeeded）
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true, options: [])
    }

    // MARK: - 2. 后台保活

    /// 进入后台或开始切集/缓冲时调用：申请后台执行时间，防止在切换窗口被系统挂起。
    func beginBackgroundTaskIfNeeded() {
        guard backgroundTaskID == .invalid else { return }
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "AudioBookPlayback") { [weak self] in
            Task { @MainActor in self?.endBackgroundTask() }
        }
    }

    func endBackgroundTask() {
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
    }

    // MARK: - 3. 锁屏信息 / 媒体键

    /// 首次播放时注册一次媒体键命令。
    func registerRemoteCommandsIfNeeded() {
        guard !commandsRegistered else { return }
        commandsRegistered = true
        let center = MPRemoteCommandCenter.shared()

        // MPRemoteCommand 回调在非主线程，统一切回 MainActor 访问隔离属性
        center.playCommand.addTarget { [weak self] _ in
            // 【v1.1.34】播放键优先走强播放（确保会话激活+强制 play），未注入时回退 toggle
            Task { @MainActor in
                if let onPlay = self?.onPlay { onPlay() } else { self?.onToggle?() }
            }; return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                if let onPause = self?.onPause { onPause() } else { self?.onToggle?() }
            }; return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.onToggle?() }; return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.onNext?() }; return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.onPrevious?() }; return .success
        }
        center.skipForwardCommand.preferredIntervals = [15, 30]
        center.skipForwardCommand.addTarget { [weak self] event in
            let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? 15
            Task { @MainActor in self?.onSkipForward?(interval) }; return .success
        }
        center.skipBackwardCommand.preferredIntervals = [15, 30]
        center.skipBackwardCommand.addTarget { [weak self] event in
            let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? 15
            Task { @MainActor in self?.onSkipBackward?(interval) }; return .success
        }
    }

    /// 更新锁屏/控制中心信息。封面异步加载后回填。
    func updateNowPlaying(title: String, artist: String?, album: String?,
                          duration: TimeInterval, elapsed: TimeInterval,
                          isPlaying: Bool, coverURL: String?, headers: [String: String]?) {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]
        if let artist, !artist.isEmpty { info[MPMediaItemPropertyArtist] = artist }
        if let album, !album.isEmpty { info[MPMediaItemPropertyAlbumTitle] = album }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info

        // 封面：URL 变化时才异步取一次，避免逐帧刷新
        if let coverURL, !coverURL.isEmpty, coverURL != lastCoverURL {
            lastCoverURL = coverURL
            Task { @MainActor in
                guard let local = await CoverLoader.shared.ensureLocal(url: coverURL, headers: headers),
                      let img = UIImage(contentsOfFile: local.path) else { return }
                var cur = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
                cur[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
                MPNowPlayingInfoCenter.default().nowPlayingInfo = cur
            }
        }
    }

    /// 仅更新进度与速率（逐帧调用，轻量）。
    func updateProgress(elapsed: TimeInterval, duration: TimeInterval, isPlaying: Bool) {
        guard var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else { return }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed
        info[MPMediaItemPropertyPlaybackDuration] = duration
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    /// 停止播放时清空锁屏信息、释放后台任务。
    func clearNowPlaying() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        lastCoverURL = ""
        endBackgroundTask()
    }
}
