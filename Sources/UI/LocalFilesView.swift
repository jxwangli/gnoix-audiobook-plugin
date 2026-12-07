import SwiftUI
import UniformTypeIdentifiers

/// 【v1.5.0】本地文件：对齐 5.8.1 LocalFiles。
/// 从「文件」App 导入本机音频，复制到插件目录后直接播放（file://，无需网络）。
struct LocalFilesView: View {
    @EnvironmentObject private var localFiles: LocalFilesStore
    @EnvironmentObject private var player: AudioPlayerManager
    @State private var showImporter = false
    @State private var message = ""

    var body: some View {
        NavigationStack {
            Group {
                if localFiles.items.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "folder.badge.plus").font(.system(size: 48)).foregroundColor(.secondary)
                        Text("还没有本地音频").font(.headline)
                        Text("导入手机里的 mp3 / m4a 等音频文件，离线也能听")
                            .font(.caption).foregroundColor(.secondary).multilineTextAlignment(.center)
                        Button { showImporter = true } label: {
                            Label("导入音频文件", systemImage: "square.and.arrow.down")
                        }.buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(localFiles.items) { item in
                            HStack(spacing: 10) {
                                Image(systemName: "music.note").foregroundColor(.orange)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.title).font(.subheadline).lineLimit(1)
                                    Text((item.fileName as NSString).pathExtension.uppercased() + " · " + item.addedAt.formatted(date: .abbreviated, time: .omitted))
                                        .font(.caption2).foregroundColor(.secondary)
                                }
                                Spacer()
                                Button {
                                    if let u = localFiles.fileURL(for: item) {
                                        player.playLocalFile(u, title: item.title)
                                        player.isPlayerExpanded = true
                                    }
                                } label: {
                                    Image(systemName: "play.circle").foregroundColor(.orange)
                                }.buttonStyle(.plain)
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) { localFiles.remove(item) } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("本地文件")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showImporter = true } label: { Image(systemName: "plus") }
                }
            }
            .fileImporter(isPresented: $showImporter, allowedContentTypes: [.audio]) { result in
                switch result {
                case .success(let url):
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                    if localFiles.importFile(from: url) != nil {
                        message = "已导入"
                    } else {
                        message = "导入失败：无法读取该文件"
                    }
                case .failure(let err):
                    message = "选择失败：\(err.localizedDescription)"
                }
            }
            .alert("导入结果", isPresented: Binding(get: { !message.isEmpty }, set: { message = $0 ? message : "" })) {
                Button("好") { message = "" }
            } message: { Text(message) }
        }
    }
}
