import SwiftUI

/// 【v1.1.2】下载管理：对齐 5.8.1 Downloads。
/// 只显示用户主动下载的章节（书名 + 章节名），不再把播放自动缓存的 hash 文件列为「已下载」。
/// 播放缓存仍用于离线秒开，但不在本页出现——这正是原版「已下载」为空的原因。
struct DownloadsView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @ObservedObject private var downloads = DownloadStore.shared
    @State private var confirmClear = false

    private var totalBytes: Int64 { downloads.items.reduce(0) { $0 + $1.sizeBytes } }

    var body: some View {
        NavigationStack {
            Group {
                if downloads.items.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "square.and.arrow.down")
                            .font(.system(size: 48)).foregroundColor(.secondary)
                        Text("还没有下载").font(.headline)
                        Text("在书的详情页点章节右边的下载按钮，或者在右上角菜单里选\"下载全部章节\"。下载好的章节没有网络也能听。")
                            .font(.caption).foregroundColor(.secondary).multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        Section {
                            HStack {
                                Text("共 \(downloads.items.count) 个章节")
                                Spacer()
                                Text(fmtSize(totalBytes)).foregroundColor(.secondary)
                            }
                        }
                        Section("已下载章节") {
                            ForEach(downloads.items) { rec in
                                HStack(spacing: 10) {
                                    Image(systemName: "music.note").foregroundColor(.orange)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(rec.title).font(.subheadline).lineLimit(1)
                                        Text("\(rec.bookTitle) · \(fmtSize(rec.sizeBytes)) · \(rec.addedAt, style: .date)")
                                            .font(.caption2).foregroundColor(.secondary).lineLimit(1)
                                    }
                                    Spacer()
                                    Button {
                                        if let local = downloads.localURL(for: rec,
                                                                          cacheDirectory: AudioFileCache.shared.cacheDirectoryURL) {
                                            player.playLocalFile(local, title: rec.title)
                                            player.isPlayerExpanded = true
                                        }
                                    } label: {
                                        Image(systemName: "play.circle").foregroundColor(.orange)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .swipeActions(edge: .trailing) {
                                    Button(role: .destructive) { remove(rec) } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("已下载")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("清空") { confirmClear = true }.disabled(downloads.items.isEmpty)
                }
            }
            .alert("确认清空下载", isPresented: $confirmClear) {
                Button("取消", role: .cancel) {}
                Button("清空", role: .destructive) {
                    AudioFileCache.shared.clearAllCachedFiles()
                    downloads.clearAll()
                }
            } message: {
                Text("将删除所有已下载的章节。书架、书签和播放记录会保留。")
            }
        }
    }

    private func remove(_ rec: DownloadedChapter) {
        AudioFileCache.shared.removeCachedFile(fileName: rec.fileName)
        downloads.remove(episodeURL: rec.episodeURL)
    }

    private func fmtSize(_ b: Int64) -> String {
        if b > 1024 * 1024 { return String(format: "%.1f MB", Double(b) / 1024 / 1024) }
        return String(format: "%.0f KB", Double(b))
    }
}
