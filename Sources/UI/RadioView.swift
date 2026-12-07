import SwiftUI

/// 【v1.5.0】我的电台：对齐 5.8.1 BroadcastDayBar / 我的电台。
/// 收藏来自书源中 live=true 的直播节目，点击直接播放。
struct RadioView: View {
    @EnvironmentObject private var radios: RadioStore
    @EnvironmentObject private var registry: SourceRegistry
    @EnvironmentObject private var player: AudioPlayerManager
    @State private var message = ""

    var body: some View {
        NavigationStack {
            Group {
                if radios.items.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "radio").font(.system(size: 48)).foregroundColor(.secondary)
                        Text("还没有收藏电台").font(.headline)
                        Text("在书源章节目录里，点直播节目右侧的收藏按钮即可加入")
                            .font(.caption).foregroundColor(.secondary).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(radios.items) { station in
                            HStack(spacing: 10) {
                                Image(systemName: "radio").foregroundColor(.orange)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(station.title).font(.subheadline).lineLimit(1)
                                    Text(station.bookTitle.isEmpty ? "直播电台" : station.bookTitle)
                                        .font(.caption2).foregroundColor(.secondary)
                                }
                                Spacer()
                                Button { play(station) } label: {
                                    Image(systemName: player.currentEpisodeURL == station.episodeURL && player.isPlaying
                                          ? "pause.circle.fill" : "play.circle")
                                        .foregroundColor(.orange)
                                }.buttonStyle(.plain)
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) { radios.remove(station) } label: {
                                    Label("移除", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("我的电台")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("清空") { radios.clearAll() }.disabled(radios.items.isEmpty)
                }
            }
            .alert("提示", isPresented: Binding(get: { !message.isEmpty }, set: { message = $0 ? message : "" })) {
                Button("好") { message = "" }
            } message: { Text(message) }
        }
    }

    private func play(_ station: RadioStation) {
        if player.currentEpisodeURL == station.episodeURL && !player.currentURL.isEmpty {
            player.toggle()
            return
        }
        guard let source = registry.source(byID: station.sourceID) else {
            message = "该电台的书源已被移除，请重新导入对应插件"
            return
        }
        Task {
            let info = await Task.detached {
                source.engine.audioInfo(source, episodeUrl: station.episodeURL)
            }.value
            await MainActor.run {
                player.play(url: info.url, title: station.title, headers: info.headers,
                            episodeURL: station.episodeURL, coverURL: station.coverURL)
                player.isPlayerExpanded = true
            }
        }
    }
}
