import SwiftUI

/// 【v1.1.7】播放队列：对齐官方音乐插件的「当前播放列表 / 播放队列」。
/// 展示当前书从上一集到结尾的顺序列表，标注「正在播放」，点选即跳转，支持从队列移除单集（本地视图）。
struct QueueSheet: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var removed: Set<String> = []

    private var item: LibraryItem? {
        library.items.first { $0.id == player.currentItemID }
    }

    private struct QueueEntry: Identifiable {
        let id: String
        let index: Int
        let episode: SstsEpisode
    }

    var body: some View {
        NavigationStack {
            Group {
                if let item {
                    let queue: [QueueEntry] = item.episodes.enumerated()
                        .filter { _, ep in !removed.contains(ep.url) }
                        .map { QueueEntry(id: $0.element.url, index: $0.offset, episode: $0.element) }
                    List {
                        Section {
                            Text("共 \(queue.count) 集 · 点选跳转，播放按此顺序继续")
                                .font(.caption).foregroundColor(.secondary)
                        }
                        ForEach(queue) { entry in
                            let idx = entry.index
                            let ep = entry.episode
                            HStack(spacing: 10) {
                                // 序号 / 当前播放标记
                                if ep.url == player.currentEpisodeURL {
                                    Image(systemName: "waveform").foregroundColor(.orange)
                                } else {
                                    Text("\(idx + 1)").font(.caption).foregroundColor(.secondary)
                                        .frame(width: 16)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(ep.title).font(.subheadline)
                                        .foregroundColor(ep.url == player.currentEpisodeURL ? .orange : .primary)
                                        .lineLimit(1)
                                    if let sec = item.episodeProgress[ep.url], sec > 0 {
                                        Text("听至 \(Int(sec) / 60)分\(Int(sec) % 60)秒")
                                            .font(.caption2).foregroundColor(.secondary)
                                    }
                                }
                                Spacer()
                                if ep.url != player.currentEpisodeURL {
                                    Button {
                                        Task { await playEpisode(ep, item: item) }
                                    } label: {
                                        Image(systemName: "play.circle").foregroundColor(.orange)
                                    }.buttonStyle(.plain)
                                }
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) { removed.insert(ep.url) } label: {
                                    Label("移出队列", systemImage: "trash")
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "list.bullet.rectangle").font(.system(size: 40)).foregroundColor(.secondary)
                        Text("暂无播放队列").foregroundColor(.secondary)
                    }
                }
            }
            .navigationTitle("播放队列")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("重置") { removed.removeAll() }.disabled(removed.isEmpty)
                }
            }
        }
    }

    private func playEpisode(_ ep: SstsEpisode, item: LibraryItem) async {
        guard let source = librarySource(item) else { return }
        let info = await Task.detached { source.engine.audioInfo(source, episodeUrl: ep.url) }.value
        let pref = BookPrefsStore.shared.pref(for: item.id)
        let cover = pref.coverOverride.isEmpty ? item.book.coverUrl : pref.coverOverride
        let resume = library.progress(for: item.id, episodeURL: ep.url)
        await MainActor.run {
            player.play(url: info.url, title: ep.title, headers: info.headers,
                        itemID: item.id, episodeURL: ep.url, resumeAt: resume, coverURL: cover)
            dismiss()
        }
    }

    private func librarySource(_ item: LibraryItem) -> SstsSource? {
        SourceRegistry.shared.source(byID: item.sourceID)
    }
}
