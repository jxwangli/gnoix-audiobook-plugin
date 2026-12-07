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

/// 书架条目详情：显示封面/进度，点击目录可继续播放（对齐 5.8.1 BookDetailScreen）
struct BookDetailView: View {
    let item: LibraryItem
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var registry: SourceRegistry
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var bookPrefs: BookPrefsStore
    @EnvironmentObject private var settings: AppSettingsStore
    @State private var reversed = false
    @State private var showBookSettings = false
    @State private var chapterFilter = ""   // 【v1.7.0】官方：筛选章节标题

    private var orderedEpisodes: [SstsEpisode] {
        let base = reversed ? item.episodes.reversed() : item.episodes
        let keyword = chapterFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        if keyword.isEmpty { return Array(base) }
        return Array(base).filter { $0.title.localizedCaseInsensitiveContains(keyword) }
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: 14) {
                    CoverImage(url: item.book.coverUrl, sourceID: item.sourceID, fallbackTitle: item.book.title)
                        .frame(width: 80, height: 110).clipped().cornerRadius(6)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.book.title).font(.headline)
                        Text(item.book.author.isEmpty ? item.sourceID : item.book.author)
                            .font(.caption).foregroundColor(.secondary)
                        Text("共 \(item.episodes.count) 集" + (item.isFinished ? " · 已完结" : ""))
                            .font(.caption2).foregroundColor(.secondary)
                    }
                }
            }
            Section {
                Button { reversed.toggle() } label: {
                    Label(reversed ? "正序显示" : "倒序显示", systemImage: "arrow.up.arrow.down")
                }
                Button { showBookSettings = true } label: {
                    Label("本书设置", systemImage: "gearshape")
                }
                // 【v1.7.0】官方：筛选章节标题
                TextField("筛选章节标题", text: $chapterFilter)
                    .textFieldStyle(.roundedBorder)
            }
            Section("目录（\(orderedEpisodes.count) 集）") {
                if orderedEpisodes.isEmpty {
                    Text("没有匹配的章节").font(.caption).foregroundColor(.secondary)
                }
                ForEach(Array(orderedEpisodes.enumerated()), id: \.element.id) { idx, ep in
                    Button {
                        Task { await playEpisode(ep) }
                    } label: {
                        HStack {
                            Image(systemName: player.currentEpisodeURL == ep.url && player.isPlaying ? "pause.circle.fill" : "play.circle")
                                .foregroundColor(.orange)
                            Text("\(idx + 1). \(ep.title)").font(.subheadline).foregroundColor(.primary).lineLimit(1)
                            Spacer()
                            let p = item.episodeProgress[ep.url] ?? 0
                            if p > 0 { Text("已听 \(Int(p))s").font(.caption2).foregroundColor(.secondary) }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .navigationTitle(item.book.title)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showBookSettings) {
            BookSettingsSheet(itemID: item.id, bookTitle: item.book.title, defaultCover: item.book.coverUrl)
                .environmentObject(bookPrefs)
                .environmentObject(settings)
                .environmentObject(library)
        }
    }

    private func playEpisode(_ ep: SstsEpisode) async {
        guard let source = registry.source(byID: item.sourceID) else { return }
        if player.currentEpisodeURL == ep.url && player.isPlaying { player.pause(); return }
        let info = await Task.detached { source.engine.audioInfo(source, episodeUrl: ep.url) }.value
        let itemID = item.id
        let resume = library.progress(for: itemID, episodeURL: ep.url)
        let p = bookPrefs.pref(for: itemID)
        let cover = p.coverOverride.isEmpty ? item.book.coverUrl : p.coverOverride
        await MainActor.run {
            player.play(url: info.url, title: ep.title, headers: info.headers,
                        itemID: itemID, episodeURL: ep.url, resumeAt: resume,
                        coverURL: cover)
            if p.speed > 0 { player.setRate(p.speed) }
        }
    }
}

/// 宿主设置页入口：复用完整的 SettingsView（v1.4.0）
struct AudioBookSettingsView: View {
    var body: some View {
        SettingsView()
    }
}
