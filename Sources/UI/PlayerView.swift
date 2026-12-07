import SwiftUI

/// 播放页：进度、倍速、音量、定时关闭、快进快退、跳过片头片尾（对齐 ssts）
struct PlayerView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @State private var showSleepTimer = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Image(systemName: "headphones.circle.fill")
                    .font(.system(size: 110))
                    .foregroundColor(.orange.opacity(0.8))

                Text(player.currentTitle.isEmpty ? "未播放" : player.currentTitle)
                    .font(.title3.bold()).multilineTextAlignment(.center)
                if player.isBuffering {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("正在下载音频…").font(.caption).foregroundColor(.secondary)
                    }
                }

                // 进度条
                VStack(spacing: 6) {
                    Slider(value: Binding(
                        get: { player.currentTime },
                        set: { new in Task { await player.seek(to: new) } }
                    ), in: 0...max(player.duration, 1))
                    HStack {
                        Text(formatTime(player.currentTime)).font(.caption).foregroundColor(.secondary)
                        Spacer()
                        Text(formatTime(player.duration)).font(.caption).foregroundColor(.secondary)
                    }
                }

                // 主控制
                HStack(spacing: 40) {
                    Button { Task { await player.skip(-15) } } label: {
                        Image(systemName: "gobackward.15").font(.system(size: 30))
                    }
                    Button { player.toggle() } label: {
                        Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 64)).foregroundColor(.orange)
                    }
                    Button { Task { await player.skip(30) } } label: {
                        Image(systemName: "forward.end.30").font(.system(size: 30))
                    }
                }

                // 倍速 / 音量
                HStack(spacing: 24) {
                    VStack {
                        Text("倍速 \(String(format: "%.1f", player.rate))x").font(.caption)
                        Slider(value: $player.rate, in: 0.5...3.0, step: 0.1).frame(width: 130)
                    }
                    VStack {
                        Text("音量 \(Int(player.volume * 100))%").font(.caption)
                        Slider(value: Binding(
                            get: { player.volume },
                            set: { v in player.setVolume(v) }
                        ), in: 0...5, step: 0.1).frame(width: 130)
                    }
                }

                // 工具
                HStack(spacing: 20) {
                    Button { showSleepTimer = true } label: {
                        Label(player.sleepTimerRemaining.map { "定时 \($0 / 60)分" } ?? "定时关闭",
                              systemImage: "timer")
                    }.buttonStyle(.bordered)
                    Button { player.cancelSleepTimer() } label: { Label("取消定时", systemImage: "timer.slash") }
                        .buttonStyle(.bordered).disabled(player.sleepTimerRemaining == nil)
                }

                Spacer()
            }
            .padding()
            .navigationTitle("播放")
            .sheet(isPresented: $showSleepTimer) { SleepTimerSheet() }
        }
    }

    private func formatTime(_ t: TimeInterval) -> String {
        guard t.isFinite && t >= 0 else { return "0:00" }
        let m = Int(t) / 60, s = Int(t) % 60
        return String(format: "%d:%02d", m, s)
    }
}

struct SleepTimerSheet: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @Environment(\.dismiss) private var dismiss
    private let options = [5, 10, 15, 30, 45, 60]
    var body: some View {
        NavigationStack {
            List(options, id: \.self) { m in
                Button("\(m) 分钟后") { player.setSleepTimer(minutes: m); dismiss() }
            }
            .navigationTitle("定时关闭")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
        .presentationDetents([.medium])
    }
}
