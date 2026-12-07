import SwiftUI

/// 【v1.5.0】下载管理：对齐 5.8.1 Downloads。
/// 列出已缓存到本地的音频文件，显示大小/日期，可播放、删除、清空。
struct DownloadsView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @State private var files: [CachedAudioFile] = []
    @State private var confirmClear = false

    private var totalBytes: Int64 { files.reduce(0) { $0 + $1.sizeBytes } }

    var body: some View {
        NavigationStack {
            Group {
                if files.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "square.and.arrow.down").font(.system(size: 48)).foregroundColor(.secondary)
                        Text("还没有下载").font(.headline)
                        Text("播放过的章节会自动缓存到本地，离线也能听")
                            .font(.caption).foregroundColor(.secondary).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        Section {
                            HStack {
                                Text("共 \(files.count) 个文件")
                                Spacer()
                                Text(fmtSize(totalBytes)).foregroundColor(.secondary)
                            }
                        }
                        Section("已下载音频") {
                            ForEach(files) { f in
                                HStack(spacing: 10) {
                                    Image(systemName: "music.note").foregroundColor(.orange)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(f.fileName).font(.caption).lineLimit(1)
                                        Text("\(fmtSize(f.sizeBytes)) · \(f.date, style: .date)")
                                            .font(.caption2).foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    Button {
                                        if let base = AudioFileCache.shared.cacheDirectoryURL {
                                            player.playLocalFile(base.appendingPathComponent(f.fileName),
                                                                 title: (f.fileName as NSString).deletingPathExtension)
                                            player.isPlayerExpanded = true
                                        }
                                    } label: {
                                        Image(systemName: "play.circle").foregroundColor(.orange)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .swipeActions(edge: .trailing) {
                                    Button(role: .destructive) { remove(f) } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("下载管理")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("清空") { confirmClear = true }.disabled(files.isEmpty)
                }
            }
            .onAppear(perform: refresh)
            .alert("确认清空下载", isPresented: $confirmClear) {
                Button("取消", role: .cancel) {}
                Button("清空", role: .destructive) {
                    let n = AudioFileCache.shared.clearAllCachedFiles()
                    refresh()
                    _ = n
                }
            } message: {
                Text("将删除所有已缓存的音频文件。书架、书签和播放记录会保留。")
            }
        }
    }

    private func refresh() { files = AudioFileCache.shared.cachedFiles() }

    private func remove(_ f: CachedAudioFile) {
        AudioFileCache.shared.removeCachedFile(fileName: f.fileName)
        refresh()
    }

    private func fmtSize(_ b: Int64) -> String {
        if b > 1024 * 1024 { return String(format: "%.1f MB", Double(b) / 1024 / 1024) }
        return String(format: "%.0f KB", Double(b) / 1024)
    }
}
