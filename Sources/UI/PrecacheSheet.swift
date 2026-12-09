import SwiftUI

/// 【v1.1.28】批量预缓存 Sheet（对齐 5.8.1 PrecacheSheet / PrecacheRow）。
/// 与「下载」不同：预缓存把接下来 N 集静默缓存到 AudioFileCache 供离线秒开，
/// 但不写入「已下载」列表（对齐官方 PrecacheSheet 语义）。
/// 串行缓存，可用「暂停全部」中断（与 DownloadStore.isPaused 联动）。
struct PrecacheSheet: View {
    let item: LibraryItem
    @EnvironmentObject private var registry: SourceRegistry
    @Environment(\.dismiss) private var dismiss

    @State private var count: Int = 5
    @State private var running = false
    @State private var done = 0
    @State private var total = 0
    @State private var failed = 0
    @State private var finishedMessage = ""
    @ObservedObject private var downloads = DownloadStore.shared

    /// 从本书最近播放的下一集开始预缓存（没有记录则从第一集）
    private var startIndex: Int {
        let target = item.lastPlayedEpisodeURL
        if target.isEmpty { return 0 }
        guard let idx = item.episodes.firstIndex(where: { $0.url == target }) else { return 0 }
        return min(idx + 1, item.episodes.count)
    }

    private var plannedEpisodes: [SstsEpisode] {
        let s = startIndex
        guard s < item.episodes.count else { return [] }
        let e = min(s + count, item.episodes.count)
        return Array(item.episodes[s..<e])
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("预缓存范围") {
                    HStack {
                        Text("起始章节")
                        Spacer()
                        Text(startIndex < item.episodes.count ? item.episodes[startIndex].title : "—")
                            .font(.caption).foregroundColor(.secondary).lineLimit(1)
                    }
                    Stepper("预缓存接下来 \(count) 集", value: $count, in: 1...50, step: 1)
                    Text("共 \(item.episodes.count) 集，将从上次听过的下一集开始缓存。")
                        .font(.caption2).foregroundColor(.secondary)
                }

                Section {
                    if running {
                        HStack {
                            ProgressView()
                            Text("预缓存 \(done)/\(total) 集 · 失败 \(failed)")
                                .font(.caption).foregroundColor(.secondary)
                        }
                        Button(role: .destructive) { downloads.isPaused = true } label: {
                            Label("暂停预缓存", systemImage: "pause.circle")
                        }
                    } else {
                        Button {
                            Task { await startPrecache() }
                        } label: {
                            Label("开始预缓存 \(count) 集", systemImage: "bolt.horizontal")
                        }
                        .disabled(plannedEpisodes.isEmpty)
                    }
                }

                if !finishedMessage.isEmpty {
                    Section {
                        Text(finishedMessage).font(.caption).foregroundColor(.secondary)
                    }
                }

                Section {
                    Text("预缓存的音频仅用于离线秒开，不进入「已下载」列表；已缓存的章节在播放时无需联网。批量缓存期间可随时暂停。")
                        .font(.caption2).foregroundColor(.secondary)
                }
            }
            .navigationTitle("批量预缓存")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .onAppear { downloads.isPaused = false }
        }
        .presentationDetents([.medium])
    }

    private func startPrecache() async {
        guard let source = registry.source(byID: item.sourceID) else { return }
        let targets = plannedEpisodes
        guard !targets.isEmpty else { return }
        await MainActor.run {
            running = true
            downloads.isPaused = false
            done = 0; failed = 0; total = targets.count
            finishedMessage = ""
        }
        for ep in targets {
            if downloads.isPaused { break }
            let info = await Task.detached { source.engine.audioInfo(source, episodeUrl: ep.url) }.value
            if !info.url.isEmpty {
                let ext = (info.url as NSString).pathExtension.lowercased()
                let local = await AudioFileCache.shared.ensureLocalFile(
                    url: info.url, headers: info.headers, ext: ext.isEmpty ? ".m4a" : "." + ext)
                await MainActor.run {
                    if local != nil { done += 1 } else { failed += 1 }
                }
            } else {
                await MainActor.run { failed += 1 }
            }
        }
        await MainActor.run {
            running = false
            let stopped = downloads.isPaused
            finishedMessage = stopped
                ? "已暂停：完成 \(done) / \(total) 集，失败 \(failed)。"
                : "预缓存完成：成功 \(done) 集，失败 \(failed) 集。"
        }
    }
}
