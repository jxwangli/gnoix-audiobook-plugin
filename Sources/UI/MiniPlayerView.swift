import SwiftUI

/// 【v1.4.0】迷你播放器：对齐 5.8.1 MiniPlayerV。
/// 悬浮在底部 TabBar 上方，显示封面/标题/进度；点击展开全屏播放页。
@MainActor
struct MiniPlayerView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var settings: AppSettingsStore

    var body: some View {
        HStack(spacing: 10) {
            // 封面
            AsyncImage(url: URL(string: player.currentCoverURL)) { phase in
                switch phase {
                case .success(let img): img.resizable().scaledToFill()
                default: Color.orange.opacity(0.18).overlay(Image(systemName: "headphones").foregroundColor(.orange))
                }
            }
            .frame(width: 40, height: 40).clipped().cornerRadius(5)

            // 标题 + 进度
            VStack(alignment: .leading, spacing: 3) {
                Text(player.currentTitle).font(.subheadline).lineLimit(1)
                if player.duration > 0 {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color(.systemFill)).frame(height: 3)
                            Capsule().fill(Color.orange)
                                .frame(width: geo.size.width * progress, height: 3)
                        }
                    }
                    .frame(height: 3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // 播放/暂停
            Button {
                player.toggle()
            } label: {
                Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 30)).foregroundColor(.orange)
            }
            .buttonStyle(.plain)

            // 下一集占位（交给调用方通过通知处理）
            Button {
                NotificationCenter.default.post(name: .audiobookNextEpisode, object: nil)
            } label: {
                Image(systemName: "forward.end.fill").font(.system(size: 18)).foregroundColor(.primary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(.regularMaterial)
        .overlay(alignment: .top) { Divider() }
        .contentShape(Rectangle())
        .onTapGesture { player.isPlayerExpanded = true }
    }

    private var progress: CGFloat {
        guard player.duration > 0 else { return 0 }
        return CGFloat(min(max(player.currentTime / player.duration, 0), 1))
    }
}

extension Notification.Name {
    static let audiobookNextEpisode = Notification.Name("audiobook.nextEpisode")
}
