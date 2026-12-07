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
        .task(id: coverURL) {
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
    @State private var bookmarkNote = ""
    @State private var showBookmarkAdded = false
    @State private var coverExpanded = false   // 【v1.3.0】GestureCover：点击封面放大

    var body: some View {
        NavigationStack {
            ZStack {
                // 【v1.3.0】PlayerAmbientGlow：封面取色生成环境光晕（对齐官方 5.8.1）
                AmbientGlow(coverURL: player.currentCoverURL, sourceID: player.currentSourceID)

            VStack(spacing: 20) {
                // 封面（点击放大/还原，对齐官方 GestureCover）
                CoverImage(url: player.currentCoverURL, sourceID: player.currentSourceID, fallbackTitle: player.currentTitle)
                    .frame(width: coverExpanded ? 260 : 200, height: coverExpanded ? 260 : 200)
                    .clipped().cornerRadius(16)
                    .shadow(radius: 8).padding(.top, 10)
                    .animation(.spring(response: 0.35), value: coverExpanded)
                    .contentShape(Rectangle())
                    .onTapGesture { coverExpanded.toggle() }

                Text(player.currentTitle.isEmpty ? "未播放" : player.currentTitle)
                    .font(.title3.bold()).multilineTextAlignment(.center).lineLimit(2)
                // 【v1.8.0】集数显示（第 N / 共 M 集）
                if player.episodeCount > 0 {
                    Text("第 \(player.episodeIndex) / \(player.episodeCount) 集")
                        .font(.caption).foregroundColor(.orange)
                }
                if player.isBuffering {
                    HStack(spacing: 6) { ProgressView(); Text("正在下载音频…").font(.caption).foregroundColor(.secondary) }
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

                // 主控制（快进步长跟随设置）
                HStack(spacing: 44) {
                    Button { Task { await player.skip(-Double(settings.seekStep)) } } label: {
                        Image(systemName: "gobackward").font(.system(size: 32))
                    }
                    Button { player.toggle() } label: {
                        Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 68)).foregroundColor(.orange)
                    }
                    Button { Task { await player.skip(Double(settings.seekStep)) } } label: {
                        Image(systemName: "forward").font(.system(size: 32))
                    }
                }

                // 工具栏：对齐 5.8.1 的 Sheet 入口
                // 【v1.8.0】新增上一集/下一集，走播放器统一队列（自动续播同链路）
                HStack(spacing: 0) {
                    ToolButton(system: "backward.end.fill", title: "上一集") {
                        Task { await playAdjacent(delta: -1) }
                    }
                    ToolButton(system: "forward.end.fill", title: "下一集") {
                        Task { await playAdjacent(delta: 1) }
                    }
                    ToolButton(system: "bookmark", title: "书签") { showBookmarks = true }
                    ToolButton(system: "timer", title: player.sleepTimerRemaining.map { "\($0 / 60)分" } ?? "定时") { showSleep = true }
                    ToolButton(system: "speedometer", title: String(format: "%.1fx", player.rate)) { showSpeed = true }
                    ToolButton(system: "list.bullet", title: "选集") { showEpisodes = true }
                }
                .padding(.horizontal)
                // 【v1.8.0】音量与快捷记书签移到次行，避免工具栏拥挤
                HStack(spacing: 0) {
                    ToolButton(system: "speaker.wave.2", title: "音量") { showVolume = true }
                    ToolButton(system: "bookmark.fill", title: "记书签") { addBookmark() }
                }
                .padding(.horizontal)

                Spacer(minLength: 0)
            }
            .padding()
            .navigationTitle("正在播放")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "chevron.down") }
                }
            }
            // Sheets
            .sheet(isPresented: $showSpeed) { SpeedSheet().environmentObject(player) }
            .sheet(isPresented: $showVolume) { VolumeSheet().environmentObject(player) }
            .sheet(isPresented: $showSleep) { SleepTimerSheet().environmentObject(player) }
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
                } footer: {
                    Text("开启后，定时到点会暂停一会儿再自动续播，并按原时长重新计时。")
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

// MARK: - 选集面板（对齐 5.8.1 EpisodeListSheet）
/// 从当前播放条目的书架记录读取分集列表，点击切换分集，支持正倒序。
struct EpisodeListSheet: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var registry: SourceRegistry
    @Environment(\.dismiss) private var dismiss
    @State private var reversed = false

    private var item: LibraryItem? { library.items.first { $0.id == player.currentItemID } }

    private var ordered: [SstsEpisode] {
        guard let eps = item?.episodes else { return [] }
        return reversed ? eps.reversed() : eps
    }

    var body: some View {
        NavigationStack {
            Group {
                if let item {
                    List {
                        Section {
                            Button { reversed.toggle() } label: {
                                Label(reversed ? "正序显示" : "倒序显示", systemImage: "arrow.up.arrow.down")
                            }
                        }
                        Section("共 \(item.episodes.count) 集") {
                            ForEach(Array(ordered.enumerated()), id: \.element.id) { idx, ep in
                                Button {
                                    Task { await play(ep, item: item); dismiss() }
                                } label: {
                                    HStack {
                                        Image(systemName: player.currentEpisodeURL == ep.url
                                              ? "play.circle.fill" : "play.circle")
                                            .foregroundColor(player.currentEpisodeURL == ep.url ? .orange : .secondary)
                                        Text("\(idx + 1). \(ep.title)").font(.subheadline).lineLimit(1)
                                        Spacer()
                                        let p = item.episodeProgress[ep.url] ?? 0
                                        if p > 0 { Text("已听 \(Int(p))s").font(.caption2).foregroundColor(.secondary) }
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "list.bullet").font(.system(size: 44)).foregroundColor(.secondary)
                        Text("当前音频没有选集列表").font(.subheadline).foregroundColor(.secondary)
                        Text("从书架打开书籍后即可在此切换分集")
                            .font(.caption2).foregroundColor(.secondary).multilineTextAlignment(.center)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle("选集")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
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
