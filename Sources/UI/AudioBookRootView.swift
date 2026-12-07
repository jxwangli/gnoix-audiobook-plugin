import SwiftUI
import GnoixPluginKit

/// 听书模块根视图：对齐 ssts 5.8.1 的 AppRootV 结构
/// 5 个主 Tab（书架/发现/搜索/插件/设置）+ MiniPlayer 悬浮条 + 全屏播放页
@MainActor
public struct AudioBookRootView: View {
    @EnvironmentObject private var registry: SourceRegistry
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var bookmarks: BookmarksStore
    @EnvironmentObject private var settings: AppSettingsStore
    private let context: GnoixModuleContext
    @State private var selection = 0

    public init(context: GnoixModuleContext) { self.context = context }

    public var body: some View {
        TabView(selection: $selection) {
            LibraryView().tabItem { Label("书架", systemImage: "books.vertical") }.tag(0)
            DiscoverView().tabItem { Label("发现", systemImage: "square.grid.2x2") }.tag(1)
            SearchView().tabItem { Label("搜索", systemImage: "magnifyingglass") }.tag(2)
            PluginsView().tabItem { Label("插件", systemImage: "puzzlepiece.extension") }.tag(3)
            SettingsView().tabItem { Label("设置", systemImage: "gearshape") }.tag(4)
        }
        .tint(context.theme.accentColor)
        // MiniPlayer 悬浮在 TabBar 上方：有播放内容且全屏未展开时显示
        .safeAreaInset(edge: .bottom) {
            if !player.currentURL.isEmpty && !player.isPlayerExpanded {
                MiniPlayerView()
            }
        }
        .fullScreenCover(isPresented: $player.isPlayerExpanded) {
            PlayerView()
                .environmentObject(registry)
                .environmentObject(library)
                .environmentObject(player)
                .environmentObject(bookmarks)
                .environmentObject(settings)
        }
        .onAppear {
            registry.configureIfNeeded(dataDirectory: context.storage.dataDirectory,
                                       cacheDirectory: context.storage.cacheDirectory,
                                       preferences: context.preferences, logger: context.logger)
            library.configure(dataDirectory: context.storage.dataDirectory)
            player.configure(dataDirectory: context.storage.dataDirectory)
            bookmarks.configure(dataDirectory: context.storage.dataDirectory)
            settings.configure(preferences: context.preferences, storage: context.storage)
        }
    }
}

/// 模块自有弹层挂载点：登录 / 人机验证 WebView
@MainActor
struct AudioBookOverlayPresenter: View {
    @State private var showLogin = false
    @State private var loginURL: String = ""

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .sheet(isPresented: $showLogin) {
                if let url = URL(string: loginURL) {
                    NavigationStack {
                        WebView(url: url).navigationTitle("登录 / 验证").toolbar {
                            ToolbarItem(placement: .confirmationAction) { Button("完成") { showLogin = false } }
                        }
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .audiobookOpenLogin)) { note in
                if let url = note.object as? String { loginURL = url; showLogin = true }
            }
    }
}

extension Notification.Name {
    static let audiobookOpenLogin = Notification.Name("audiobook.openLogin")
}
