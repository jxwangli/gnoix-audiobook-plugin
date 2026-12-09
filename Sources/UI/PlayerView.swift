import SwiftUI
import UIKit

/// 【v1.3.0】PlayerAmbientGlow：从封面取主色生成全屏环境光晕（对齐官方 5.8.1）。
/// 封面通过 CoverLoader 落到本地后，缩小取样计算平均色，避免全图解码开销。
private struct AmbientGlow: View {
    let coverURL: String
    let sourceID: String
    @EnvironmentObject private var registry: SourceRegistry
    @State private var glow: Color = .orange.opacity(0.18)

    var body: some View {
        ZStack {
            RadialGradient(gradient: Gradient(colors: [glow.opacity(0.55), Color.clear]),
                           center: .top, startRadius: 40, endRadius: 420)
            LinearGradient(gradient: Gradient(colors: [Color.clear, glow.opacity(0.25)]),
                           startPoint: .center, endPoint: .bottom)
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.6), value: glow)
        .task(id: "\(coverURL)-\(AppSettingsStore.shared.playerSkin)") {
            // 【v1.1.7】播放页皮肤：非 0 用固定配色，不再取封面色
            let skin = AppSettingsStore.shared.playerSkin
            if skin != 0 {
                let c: UIColor = skin == 1 ? UIColor(red: 0.12, green: 0.14, blue: 0.22, alpha: 1) // 深空蓝
                    : skin == 2 ? UIColor(red: 0.35, green: 0.20, blue: 0.10, alpha: 1)             // 暖阳棕
                    : UIColor(red: 0.08, green: 0.22, blue: 0.18, alpha: 1)                          // 墨绿
                glow = Color(c).opacity(0.55)
                return
            }
            guard !coverURL.isEmpty else { return }
            let headers = registry.coverHeaders(sourceID: sourceID, coverURL: coverURL)
            guard let local = await CoverLoader.shared.ensureLocal(url: coverURL, headers: headers),
                  let ui = UIImage(contentsOfFile: local.path) else { return }
            let c = ui.averageColor()
            await MainActor.run { glow = Color(c).opacity(0.32) }
        }
    }
}

private extension UIImage {
    /// 缩放至 24x24 取平均色，跳过透明像素。
    func averageColor() -> UIColor {
        let size = CGSize(width: 24, height: 24)
        let renderer = UIGraphicsImageRenderer(size: size)
        let img = renderer.image { _ in self.draw(in: CGRect(origin: .zero, size: size)) }
        guard let cg = img.cgImage, let data = cg.dataProvider?.data,
              let ptr = CFDataGetBytePtr(data) else { return .orange }
        var r = 0, g = 0, b = 0, n = 0
        let w = cg.width, h = cg.height
        for y in 0..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                let a = ptr[i + 3]
                if a < 32 { continue }
                r += Int(ptr[i]); g += Int(ptr[i + 1]); b += Int(ptr[i + 2]); n += 1
            }
        }
        guard n > 0 else { return .orange }
        return UIColor(red: CGFloat(r / n) / 255, green: CGFloat(g / n) / 255,
                       blue: CGFloat(b / n) / 255, alpha: 1)
    }
}

/// 【v1.4.0】全屏播放页：对齐 5.8.1 PlayerScreen + SpeedSheet/VolumeSheet/SleepSheet/BookmarkSheet。
struct PlayerView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var settings: AppSettingsStore
    @EnvironmentObject private var bookmarks: BookmarksStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var registry: SourceRegistry
    @Environment(\.dismiss) private var dismiss

    @State private var showSpeed = false
    @State private var showVolume = false
    @State private var showSleep = false
    @State private var showBookmarks = false
    @State private var showEpisodes = false
    @State private var showFullChapters = false      // 【v1.1.11】右上角列表 → 全屏整页目录
    @State private var showSkip = false              // 【v1.1.4】片头尾设置
    @State private var showSourceSwitch = false      // 【v1.1.7】换源面板
    @State private var isSwitching = false
    @State private var bookmarkNote = ""
    @State private var showBookmarkAdded = false
    @State private var coverExpanded = false   // 【v1.3.0】GestureCover：点击封面放大

    var body: some View {
        NavigationStack {
            ZStack {
                // 【v1.3.0】PlayerAmbientGlow：封面取色生成环境光晕（对齐官方 5.8.1）
                AmbientGlow(coverURL: player.currentCoverURL, sourceID: player.currentSourceID)

            VStack(spacing: 16) {
                // 【v1.1.4】封面：对齐官方大封面（约屏幕宽 60%，正方形）
                CoverImage(url: player.currentCoverURL, sourceID: player.currentSourceID, fallbackTitle: player.currentTitle)
                    .frame(width: coverExpanded ? 300 : 250, height: coverExpanded ? 300 : 250)
                    .clipped().cornerRadius(16)
                    .shadow(radius: 8).padding(.top, 6)
                    .animation(.spring(response: 0.35), value: coverExpanded)
                    .contentShape(Rectangle())
                    .onTapGesture { coverExpanded.toggle() }

                // 【v1.1.4】标题区：章节标题 + 副标题(书名·作者) + 橙色集数胶囊「第N/M集·目录>」+ 已在书架
                VStack(spacing: 6) {
                    Text(player.currentTitle.isEmpty ? "未播放" : player.currentTitle)
                        .font(.headline.bold()).multilineTextAlignment(.center).lineLimit(2)
                    if let it = currentLibraryItem {
                        let presenters = [it.book.author, it.book.artist].filter { !$0.isEmpty }.joined(separator: "·")
                        Text("\(it.book.title)\(presenters.isEmpty ? "" : " | \(presenters)")")
                            .font(.caption).foregroundColor(.secondary).multilineTextAlignment(.center).lineLimit(1)
                    }
                    HStack(spacing: 8) {
                        if player.episodeCount > 0 {
                            Button { showEpisodes = true } label: {
                                HStack(spacing: 3) {
                                    Text("第 \(player.episodeIndex) / \(player.episodeCount) 集")
                                    Image(systemName: "chevron.right").font(.caption2)
                                }
                                .font(.caption2.weight(.semibold)).foregroundColor(.orange)
                                .padding(.horizontal, 10).padding(.vertical, 4)
                                .background(Color.orange.opacity(0.12)).cornerRadius(12)
                            }
                            .buttonStyle(.plain)
                        }
                        Button { toggleShelf() } label: {
                            HStack(spacing: 3) {
                                Image(systemName: isInShelf ? "heart.fill" : "heart")
                                Text(isInShelf ? "已在书架" : "加入书架")
                            }
                            .font(.caption2.weight(.semibold)).foregroundColor(.pink)
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .background(Color.pink.opacity(0.12)).cornerRadius(12)
                        }
                        .buttonStyle(.plain)
                    }
                    if player.isBuffering {
                        HStack(spacing: 6) { ProgressView(); Text("正在下载音频…").font(.caption).foregroundColor(.secondary) }
                    }
                }

                // 进度
                VStack(spacing: 4) {
                    Slider(value: Binding(
                        get: { player.currentTime },
                        set: { new in Task { await player.seek(to: new) } }
                    ), in: 0...max(player.duration, 1))
                    HStack {
                        Text(formatTime(player.currentTime)).font(.caption).foregroundColor(.secondary).monospacedDigit()
                        Spacer()
                        Text(formatTime(player.duration)).font(.caption).foregroundColor(.secondary).monospacedDigit()
                    }
                }
                .padding(.horizontal)

                // 【v1.1.4】主控制5键：上一集 | 后退 | 播放 | 前进 | 下一集（对齐官方）
                HStack(spacing: 0) {
                    Button { Task { await playAdjacent(delta: -1) } } label: {
                        Image(systemName: "backward.end.fill").font(.system(size: 26))
                    }.frame(maxWidth: .infinity)
                    Button { Task { await player.skip(-Double(settings.seekStep)) } } label: {
                        Image(systemName: "gobackward").font(.system(size: 30))
                    }.frame(maxWidth: .infinity)
                    Button { player.toggle() } label: {
                        Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 64)).foregroundColor(.orange)
                    }.frame(maxWidth: .infinity)
                    Button { Task { await player.skip(Double(settings.seekStep)) } } label: {
                        Image(systemName: "forward").font(.system(size: 30))
                    }.frame(maxWidth: .infinity)
                    Button { Task { await playAdjacent(delta: 1) } } label: {
                        Image(systemName: "forward.end.fill").font(.system(size: 26))
                    }.frame(maxWidth: .infinity)
                }
                .padding(.horizontal, 4)

                // 【v1.1.4】底部工具栏4键：倍速 | 音量 | 片头尾 | 定时（对齐官方）
                HStack(spacing: 0) {
                    ToolButton(system: "speedometer", title: String(format: "%.1fx", player.rate)) { showSpeed = true }
                    ToolButton(system: "speaker.wave.2", title: "音量") { showVolume = true }
                    ToolButton(system: "timelapse", title: "片头尾") { showSkip = true }
                    ToolButton(system: "timer", title: player.sleepTimerRemaining.map { "\($0 / 60)分" } ?? "定时") { showSleep = true }
                }
                .padding(.horizontal)

                Spacer(minLength: 0)
            }
            .padding()
            // 【v1.1.4】顶部中间显示来源名（官方显示「喜马拉雅」），左右放收起/书签/目录
            .navigationTitle(sourceName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(systemName: "chevron.down") }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 16) {
                        // 【v1.1.7】一键换源：当前源播不了时切到其他书源的同名书继续播
                        Button { showSourceSwitch = true } label: { Image(systemName: "arrow.triangle.swap") }
                        Button { showBookmarks = true } label: { Image(systemName: "bookmark") }
                        // 【v1.1.11】右上角列表 → 全屏整页目录（区别于「目录」胶囊的半屏目录）
                        Button { showFullChapters = true } label: { Image(systemName: "list.bullet") }
                    }
                }
            }
            // Sheets
            .sheet(isPresented: $showSpeed) { SpeedSheet().environmentObject(player) }
            .sheet(isPresented: $showVolume) { VolumeSheet().environmentObject(player) }
            // 【v1.1.28】补注入 settings：SleepTimerSheet 新增「定时结束前渐弱」开关读取设置
            .sheet(isPresented: $showSleep) { SleepTimerSheet().environmentObject(player).environmentObject(settings) }
            .sheet(isPresented: $showBookmarks) {
                BookmarkSheet()
                    .environmentObject(player)
                    .environmentObject(bookmarks)
                    .environmentObject(library)
                    .environmentObject(registry)
            }
            .sheet(isPresented: $showEpisodes) {
                EpisodeListSheet()
                    .environmentObject(player)
                    .environmentObject(library)
                    .environmentObject(registry)
            }
            .sheet(isPresented: $showSkip) {
                SkipIntroSheet().environmentObject(settings).environmentObject(player)
            }
            // 【v1.1.7】换源面板：搜索其他书源的同名书，点选后切源继续播
            .sheet(isPresented: $showSourceSwitch) {
                SourceSwitchSheet(currentItemID: player.currentItemID,
                                  currentEpisodeURL: player.currentEpisodeURL,
                                  currentSourceID: player.currentSourceID) { alt in
                    showSourceSwitch = false
                    guard let alt else { return }
                    isSwitching = true
                    player.play(url: alt.url, title: alt.title, headers: alt.headers,
                                itemID: alt.itemID, episodeURL: alt.episodeURL,
                                resumeAt: alt.resumeAt, coverURL: alt.coverURL)
                }
                .environmentObject(registry)
            }
            // 【v1.1.13】详情页=全屏整页目录：覆盖播放页整屏；与书架点书名、半屏「详情页」同一页
            .fullScreenCover(isPresented: $showFullChapters) {
                NavigationStack {
                    FullChapterListView(focusItem: nil)
                        .environmentObject(player)
                        .environmentObject(library)
                        .environmentObject(registry)
                        .environmentObject(settings)
                        .environmentObject(BookPrefsStore.shared)
                }
            }
            .alert("书签已保存", isPresented: $showBookmarkAdded) {
                Button("好", role: .cancel) {}
            }
            .onAppear {
                // 应用默认倍速（仅首次打开本集时）
                if player.rate == 1.0 && settings.defaultSpeed != 1.0 { player.setRate(settings.defaultSpeed) }
            }
            } // ZStack
        }
    }

    // 【v1.1.4】播放页顶部信息：来源名 / 当前书 / 是否在书架
    private var sourceName: String {
        guard let sid = player.currentItemID,
              let sep = sid.range(of: "||") else { return "" }
        let id = String(sid[..<sep.lowerBound])
        return registry.source(byID: id)?.name ?? ""
    }
    private var currentLibraryItem: LibraryItem? {
        library.items.first { $0.id == player.currentItemID }
    }
    private var isInShelf: Bool {
        guard let it = currentLibraryItem else { return false }
        return library.containsTitle(it.book.title)
    }
    /// 【v1.1.5】红心：在书架则移除，否则重新加入（按书名判断，与去重口径一致）
    private func toggleShelf() {
        guard let it = currentLibraryItem else { return }
        if library.containsTitle(it.book.title) {
            library.remove(it)
        } else {
            library.addOrUpdate(sourceID: it.sourceID, book: it.book, episodes: it.episodes)
        }
    }

    /// 【v1.8.0】上一集/下一集：走播放器统一队列（与播完自动续播同一链路）
    private func playAdjacent(delta: Int) async {
        await player.playAdjacent(delta: delta)
    }

    private func addBookmark() {
        let bm = Bookmark(
            bookID: player.currentItemID ?? "",
            bookTitle: player.currentTitle,
            episodeURL: player.currentEpisodeURL ?? player.currentURL,
            episodeTitle: player.currentTitle,
            seconds: player.currentTime,
            note: bookmarkNote
        )
        bookmarks.add(bm)
        showBookmarkAdded = true
    }

    private func formatTime(_ t: TimeInterval) -> String {
        guard t.isFinite && t >= 0 else { return "0:00" }
        let m = Int(t) / 60, s = Int(t) % 60
        return String(format: "%d:%02d", m, s)
    }
}

private struct ToolButton: View {
    let system: String
    let title: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: system).font(.system(size: 22))
                Text(title).font(.caption2)
            }
            .frame(maxWidth: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 片头尾（v1.1.4，对齐官方「片头尾」入口）
struct SkipIntroSheet: View {
    @EnvironmentObject private var settings: AppSettingsStore
    @EnvironmentObject private var player: AudioPlayerManager
    @Environment(\.dismiss) private var dismiss
    private var itemID: String? { player.currentItemID }
    private var currentSec: Int { Int(player.currentTime) }
    private var outroFromEnd: Int { player.duration > 0 ? Int(player.duration - player.currentTime) : -1 }
    private var pref: BookPreference { itemID.map { BookPrefsStore.shared.pref(for: $0) } ?? BookPreference() }

    var body: some View {
        NavigationStack {
            Form {
                Section(header: Text("跳过片头尾（秒）")) {
                    Stepper(value: Binding(
                        get: { settings.skipIntro },
                        set: { settings.setSkipIntro($0) }
                    ), in: 0...300, step: 5) {
                        HStack { Text("片头"); Spacer(); Text("\(settings.skipIntro) 秒").foregroundColor(.secondary) }
                    }
                    Stepper(value: Binding(
                        get: { settings.skipOutro },
                        set: { settings.setSkipOutro($0) }
                    ), in: 0...300, step: 5) {
                        HStack { Text("片尾"); Spacer(); Text("\(settings.skipOutro) 秒").foregroundColor(.secondary) }
                    }
                }
                // 【v1.1.7】按剧集记住：在当前集播放到片头结束/片尾开始处点一下，后续集自动应用
                Section(header: Text("按剧集记住（对齐官方「记住片头/片尾」）")) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("设当前位置为片头结束").font(.subheadline)
                            Text(pref.introMark >= 0 ? "已记住：\(pref.introMark) 秒" : "当前 \(currentSec) 秒")
                                .font(.caption2).foregroundColor(.secondary)
                        }
                        Spacer()
                        Button("记住") {
                            guard let itemID else { return }
                            BookPrefsStore.shared.update(id: itemID) { $0.introMark = currentSec }
                        }.buttonStyle(.bordered)
                    }
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("设当前位置为片尾开始").font(.subheadline)
                            Text(pref.outroFromEnd >= 0 ? "已记住：结尾前 \(pref.outroFromEnd) 秒" : "距结尾 \(outroFromEnd) 秒")
                                .font(.caption2).foregroundColor(.secondary)
                        }
                        Spacer()
                        Button("记住") {
                            guard let itemID else { return }
                            BookPrefsStore.shared.update(id: itemID) { $0.outroFromEnd = max(0, outroFromEnd) }
                        }.buttonStyle(.bordered)
                    }
                    Button(role: .destructive) {
                        guard let itemID else { return }
                        BookPrefsStore.shared.update(id: itemID) { $0.introMark = -1; $0.outroFromEnd = -1 }
                    } label: {
                        Text("清除本书记忆的片头尾位置")
                    }
                }
                Section {
                    Text("0 表示不跳过。「按剧集记住」优先于全局秒数设置，后续集自动生效。")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            .navigationTitle("片头尾")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } } }
        }
    }
}

// MARK: - 倍速
struct SpeedSheet: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @Environment(\.dismiss) private var dismiss
    private let speeds: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0]
    var body: some View {
        NavigationStack {
            List(speeds, id: \.self) { s in
                Button {
                    player.setRate(s); dismiss()
                } label: {
                    HStack {
                        Text(String(format: "%.2fx", s))
                        Spacer()
                        if abs(player.rate - s) < 0.01 { Image(systemName: "checkmark").foregroundColor(.orange) }
                    }
                }
            }
            .navigationTitle("播放倍速")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } } }
        }
        .presentationDetents([.medium])
    }
}

// MARK: - 音量
struct VolumeSheet: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Text("音量 \(Int(player.volume * 100))%").font(.title3.bold())
                HStack {
                    Image(systemName: "speaker").foregroundColor(.secondary)
                    Slider(value: Binding(get: { player.volume }, set: { player.setVolume($0) }), in: 0...5, step: 0.05)
                    Image(systemName: "speaker.wave.3").foregroundColor(.secondary)
                }
                Text("可放大到 500%，适合声音本来就小的书；过大可能失真。")
                    .font(.caption).foregroundColor(.secondary).multilineTextAlignment(.center)
                Spacer()
            }
            .padding()
            .navigationTitle("音量")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } } }
        }
        .presentationDetents([.medium])
    }
}

// MARK: - 定时
struct SleepTimerSheet: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var settings: AppSettingsStore
    @Environment(\.dismiss) private var dismiss
    private let options = [5, 10, 15, 30, 45, 60]
    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(options, id: \.self) { m in
                        Button("\(m) 分钟后") {
                            player.setSleepTimer(minutes: m, resume: settings.sleepResume)
                            dismiss()
                        }
                    }
                }
                Section {
                    Button("本集播放完毕后暂停") { player.setSleepTimer(minutes: 0); dismiss() }
                }
                // 【v1.7.0】官方：定时结束后接着播
                Section {
                    Toggle("定时结束后接着播", isOn: Binding(
                        get: { settings.sleepResume },
                        set: { settings.setSleepResume($0) }
                    ))
                    // 【v1.1.28】官方：定时结束前渐弱
                    Toggle("定时结束前渐弱", isOn: Binding(
                        get: { settings.sleepFade },
                        set: { settings.setSleepFade($0) }
                    ))
                } footer: {
                    Text("「接着播」到点会暂停一会儿再自动续播并重新计时；「渐弱」会在最后 10 秒把音量缓缓降到 0。")
                }
                if player.sleepTimerRemaining != nil {
                    Section {
                        Button(role: .destructive) { player.cancelSleepTimer(); dismiss() } label: {
                            Label("取消定时", systemImage: "timer.slash")
                        }
                    }
                }
            }
            .navigationTitle("定时关闭")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - 书签列表
struct BookmarkSheet: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var bookmarks: BookmarksStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var registry: SourceRegistry
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if bookmarks.items.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "bookmark").font(.system(size: 44)).foregroundColor(.secondary)
                        Text("还没有书签").font(.subheadline).foregroundColor(.secondary)
                        Text("听书时在播放页点「记书签」，即可记下当前位置")
                            .font(.caption2).foregroundColor(.secondary).multilineTextAlignment(.center)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(bookmarks.items) { bm in
                            Button {
                                Task { @MainActor in
                                    await jumpToBookmark(bm)
                                    dismiss()
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(bm.bookTitle.isEmpty ? "书签" : bm.bookTitle).font(.subheadline).lineLimit(1)
                                    HStack {
                                        Text(formatTime(bm.seconds)).font(.caption).monospacedDigit().foregroundColor(.orange)
                                        if !bm.note.isEmpty { Text(bm.note).font(.caption2).foregroundColor(.secondary).lineLimit(1) }
                                    }
                                    Text(bm.createdAt, style: .relative).font(.caption2).foregroundColor(.secondary)
                                }
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) { bookmarks.remove(bm) } label: { Label("删除", systemImage: "trash") }
                            }
                        }
                    }
                }
            }
            .navigationTitle("书签（\(bookmarks.items.count)）")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("清空") { bookmarks.clearAll() }.disabled(bookmarks.items.isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    /// 【v1.8.0】书签跨集跳转：同一集直接 seek；其他集重新解析音频并续播到书签位置
    private func jumpToBookmark(_ bm: Bookmark) async {
        if player.currentEpisodeURL == bm.episodeURL && !player.currentURL.isEmpty {
            await player.seek(to: bm.seconds)
            return
        }
        guard let item = library.items.first(where: { $0.id == bm.bookID }),
              let source = registry.source(byID: item.sourceID) else {
            // 找不到对应书（可能已移出书架）：至少给出提示
            player.currentTitle = bm.episodeTitle
            await player.seek(to: bm.seconds)
            return
        }
        let ep = item.episodes.first { $0.url == bm.episodeURL }
        let info = await Task.detached { source.engine.audioInfo(source, episodeUrl: bm.episodeURL) }.value
        let pref = BookPrefsStore.shared.pref(for: item.id)
        let cover = pref.coverOverride.isEmpty ? item.book.coverUrl : pref.coverOverride
        player.play(url: info.url, title: ep?.title ?? bm.episodeTitle, headers: info.headers,
                    itemID: item.id, episodeURL: bm.episodeURL, resumeAt: bm.seconds, coverURL: cover)
        if pref.speed > 0 { player.setRate(pref.speed) }
    }

    private func formatTime(_ t: TimeInterval) -> String {
        guard t.isFinite && t >= 0 else { return "0:00" }
        return String(format: "%d:%02d", Int(t) / 60, Int(t) % 60)
    }
}

// MARK: - 选集面板（对齐 5.8.1 EpisodeListSheet / 章节页）
/// 从当前播放条目的书架记录读取分集列表：状态行 + 分段标签(全部/1-50/51-100)
/// + 每集「已听完/听至 X分X秒·NN%」+ 当前播放高亮 + 播放中动画 + 下载图标。
struct EpisodeListSheet: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var registry: SourceRegistry
    @Environment(\.dismiss) private var dismiss
    @State private var reversed = false
    @State private var showSearch = false
    @State private var chapterFilter = ""
    @State private var downloaded: Set<String> = []
    @State private var selectedSegment = 0

    private var item: LibraryItem? { library.items.first { $0.id == player.currentItemID } }

    /// 【v1.1.11】当前播放集在目录里的序号（1-based），供「正在播第 N 集」副标题
    private var currentIndex: Int {
        guard let item, let url = player.currentEpisodeURL else { return 0 }
        return (item.episodes.firstIndex { $0.url == url } ?? -1) + 1
    }

    /// 官方分段标签：全部 / 1-50 / 51-100 …
    private var segments: [(label: String, range: ClosedRange<Int>?)] {
        guard let eps = item?.episodes, !eps.isEmpty else { return [] }
        var arr: [(String, ClosedRange<Int>?)] = [("全部", nil)]
        var start = 0
        while start < eps.count {
            let end = min(start + 50, eps.count) - 1
            arr.append(("\(start + 1)-\(end + 1)", start...end))
            start = end + 1
        }
        return arr
    }

    private struct EpisodePair: Identifiable {
        let idx: Int
        let ep: SstsEpisode
        var id: String { ep.id }
    }

    private var filteredEpisodes: [EpisodePair] {
        guard let eps = item?.episodes else { return [] }
        let kw = chapterFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        var pairs = eps.enumerated().filter { _, ep in
            kw.isEmpty || ep.title.localizedCaseInsensitiveContains(kw)
        }
        if selectedSegment > 0, selectedSegment < segments.count, let range = segments[selectedSegment].range {
            pairs = pairs.filter { range.contains($0.offset) }
        }
        let mapped = pairs.map { EpisodePair(idx: $0.offset + 1, ep: $0.element) }
        return reversed ? Array(mapped.reversed()) : mapped
    }

    var body: some View {
        NavigationStack {
            Group {
                if let item {
                    // 【v1.1.10】打开选集自动定位到当前播放集（如第360集），
                    // 不再从顶部第1集开始。用 ScrollViewReader + 当前集 URL 滚动。
                    ScrollViewReader { proxy in
                    List {
                        // 【v1.1.11】对齐 5.8.1 半屏「目录」：副标题「正在播第 N 集 · 共 M 集」
                        Section {
                            HStack {
                                Text("正在播第 \(currentIndex) 集 · 共 \(item.episodes.count) 集")
                                    .font(.caption).foregroundColor(.secondary)
                                Spacer()
                                // 【v1.1.28】补齐半屏选集的搜索/倒序入口（完整版在 FullChapterListView）
                                Button { showSearch.toggle() } label: { Image(systemName: "magnifyingglass").font(.caption) }
                                Button { reversed.toggle() } label: { Image(systemName: "arrow.up.arrow.down").font(.caption) }
                            }
                        }

                        // 【v1.1.28】章节搜索框（对齐 5.8.1 EpisodeListSheet 筛选章节）
                        if showSearch {
                            Section {
                                TextField("筛选章节标题", text: $chapterFilter).textFieldStyle(.roundedBorder)
                            }
                        }

                        // 【v1.1.28】分段标签 全部 / 1-50 / 51-100…（对齐 5.8.1）
                        if segments.count > 1 {
                            Section {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 8) {
                                        ForEach(segments.indices, id: \.self) { i in
                                            Button { selectedSegment = i } label: {
                                                Text(segments[i].label).font(.caption2)
                                                    .padding(.horizontal, 10).padding(.vertical, 5)
                                                    .background(selectedSegment == i ? Color.orange.opacity(0.18) : Color(.secondarySystemBackground))
                                                    .foregroundColor(selectedSegment == i ? .orange : .primary)
                                                    .cornerRadius(12)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                            }
                        }

                        // 章节列表（带序号）
                        Section {
                            ForEach(filteredEpisodes) { pair in
                                episodeRow(pair.ep, index: pair.idx, item: item)
                                    .id(pair.ep.url)   // 【v1.1.10】稳定 id，供 scrollTo 定位
                            }
                        }
                    }
                    // sheet 弹出后延迟滚动到当前播放集，等 List 布局完成
                    .onAppear {
                        guard let url = player.currentEpisodeURL else { return }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                            withAnimation(nil) { proxy.scrollTo(url, anchor: .top) }
                        }
                    }
                    } // ScrollViewReader
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "list.bullet").font(.system(size: 44)).foregroundColor(.secondary)
                        Text("当前音频没有选集列表").font(.subheadline).foregroundColor(.secondary)
                        Text("从书架打开书籍后即可在此切换分集")
                            .font(.caption2).foregroundColor(.secondary).multilineTextAlignment(.center)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle("目录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // 【v1.1.11】对齐 5.8.1 半屏目录：左「完成」、右「详情页」
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("详情页") {
                        dismiss()
                        if let item { NotificationCenter.default.post(name: .audiobookOpenBookDetail, object: item.id) }
                    }
                    .foregroundColor(.orange)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    /// 【v1.1.11】对齐 5.8.1 半屏目录行：序号 + 标题 + 进度，当前集高亮 + 右侧小喇叭，无下载箭头
    @ViewBuilder
    private func episodeRow(_ ep: SstsEpisode, index: Int, item: LibraryItem) -> some View {
        let isCurrent = player.currentEpisodeURL == ep.url
        let progress = item.episodeProgress[ep.url] ?? 0
        let isFinished = item.finishedEpisodes.contains(ep.url) || item.isFinished
        HStack(spacing: 10) {
            Button {
                Task { await play(ep, item: item); dismiss() }
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(index). \(ep.title)")
                            .font(.subheadline)
                            .foregroundColor(isCurrent ? .orange : .primary)
                            .lineLimit(1)
                        if isCurrent && player.duration > 0 && player.currentTime > 0 {
                            Text("听至 \(fmtClock(player.currentTime)) · \(Int(player.currentTime / player.duration * 100))%")
                                .font(.caption2).foregroundColor(.orange)
                        } else if isFinished {
                            Text("已听完").font(.caption2).foregroundColor(.green)
                        } else if progress > 0 {
                            Text("已听 \(fmtClock(progress))").font(.caption2).foregroundColor(.secondary)
                        }
                    }
                    Spacer()
                    // 当前集右侧小喇叭（对齐官方「正在播」标识）
                    if isCurrent {
                        Image(systemName: "speaker.wave.2.fill").foregroundColor(.orange).frame(width: 16)
                    }
                }
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 4)
        .listRowBackground(isCurrent ? Color.orange.opacity(0.12) : nil)
    }

    private func fmtClock(_ t: TimeInterval) -> String {
        guard t.isFinite && t >= 0 else { return "0分0秒" }
        return "\(Int(t) / 60)分\(Int(t) % 60)秒"
    }

    private func download(_ ep: SstsEpisode, item: LibraryItem) async {
        guard let source = registry.source(byID: item.sourceID) else { return }
        let info = await Task.detached { source.engine.audioInfo(source, episodeUrl: ep.url) }.value
        guard !info.url.isEmpty else { return }
        let local = await AudioFileCache.shared.ensureLocalFile(url: info.url, headers: info.headers, ext: ".mp3")
        if let local {
            await MainActor.run {
                DownloadStore.shared.add(episodeURL: ep.url, title: ep.title,
                                         bookTitle: item.book.title, sourceID: item.sourceID, localFile: local)
                downloaded.insert(ep.url)
            }
        }
    }

    private func play(_ ep: SstsEpisode, item: LibraryItem) async {
        guard let source = registry.source(byID: item.sourceID) else { return }
        let info = await Task.detached { source.engine.audioInfo(source, episodeUrl: ep.url) }.value
        let resume = library.progress(for: item.id, episodeURL: ep.url)
        let p = BookPrefsStore.shared.pref(for: item.id)
        let cover = p.coverOverride.isEmpty ? item.book.coverUrl : p.coverOverride
        await MainActor.run {
            player.play(url: info.url, title: ep.title, headers: info.headers,
                        itemID: item.id, episodeURL: ep.url, resumeAt: resume, coverURL: cover)
            if p.speed > 0 { player.setRate(p.speed) }
        }
    }
}
