import SwiftUI
import WebKit

/// 轻量 WebView：用于源登录 / 人机验证（render/sniff/loginUrl 场景在插件里的落点）
struct WebView: UIViewRepresentable {
    let url: URL
    func makeUIView(context: Context) -> WKWebView {
        let web = WKWebView()
        web.load(URLRequest(url: url))
        return web
    }
    func updateUIView(_ web: WKWebView, context: Context) {}
}

/// 书架条目详情：显示已缓存章节与进度，可继续播放
struct BookDetailView: View {
    let item: LibraryItem
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var registry: SourceRegistry

    var body: some View {
        List {
            Section {
                HStack {
                    AsyncImage(url: URL(string: item.book.coverUrl)) { phase in
                        switch phase {
                        case .success(let img): img.resizable().scaledToFit()
                        default: Color.orange.opacity(0.15).overlay(Image(systemName: "book.fill"))
                        }
                    }.frame(width: 80, height: 110).clipped().cornerRadius(6)
                    VStack(alignment: .leading) {
                        Text(item.book.title).font(.headline)
                        Text(item.book.author).font(.caption).foregroundColor(.secondary)
                    }
                }
            }
            Section("目录（\(item.episodes.count) 集）") {
                ForEach(Array(item.episodes.enumerated()), id: \.element.id) { idx, ep in
                    HStack {
                        Image(systemName: "play.circle").foregroundColor(.orange)
                        Text("\(idx + 1). \(ep.title)").font(.subheadline)
                        Spacer()
                        let p = item.episodeProgress[ep.url] ?? 0
                        if p > 0 { Text("\(Int(p))s").font(.caption2).foregroundColor(.secondary) }
                    }
                }
            }
        }
        .navigationTitle(item.book.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 设置页：源插件管理入口（作为模块设置页）
struct AudioBookSettingsView: View {
    @EnvironmentObject private var registry: SourceRegistry
    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        List {
            Section("内容") {
                NavigationLink { PluginsView() } label: {
                    Label("听书源插件管理", systemImage: "puzzlepiece.extension")
                }
                Text("已安装 \(registry.installed.count) 个插件 / \(registry.allSources.count) 个源")
                    .font(.caption).foregroundColor(.secondary)
                Text("书架 \(library.items.count) 本").font(.caption).foregroundColor(.secondary)
            }
            Section("关于") {
                Text("听书插件 · API v1").font(.caption)
                Text("源插件体系移植自 whykang/ssts--Android").font(.caption2).foregroundColor(.secondary)
            }
        }
        .navigationTitle("听书设置")
    }
}
