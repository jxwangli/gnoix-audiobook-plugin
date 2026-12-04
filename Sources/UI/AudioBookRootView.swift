import SwiftUI
import GnoixPluginKit

/// 听书模块根视图：对齐 ssts 四页结构（书架 / 发现 / 播放 / 插件）
@MainActor
public struct AudioBookRootView: View {
    @EnvironmentObject private var registry: SourceRegistry
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayerManager
    private let context: GnoixModuleContext
    @State private var selection = 0

    public init(context: GnoixModuleContext) { self.context = context }

    public var body: some View {
        TabView(selection: $selection) {
            LibraryView().tabItem { Label("书架", systemImage: "books.vertical") }.tag(0)
            DiscoverView().tabItem { Label("发现", systemImage: "square.grid.2x2") }.tag(1)
            PlayerView().tabItem { Label("播放", systemImage: "play.circle") }.tag(2)
            PluginsView().tabItem { Label("插件", systemImage: "puzzlepiece.extension") }.tag(3)
        }
        .tint(context.theme.accentColor)
        .onAppear {
            // 保证共享管理器已配置（context 可能晚于环境对象注入到达）
            registry.configureIfNeeded(dataDirectory: context.storage.dataDirectory,
                                       cacheDirectory: context.storage.cacheDirectory,
                                       preferences: context.preferences, logger: context.logger)
            library.configure(dataDirectory: context.storage.dataDirectory)
            player.configure(dataDirectory: context.storage.dataDirectory)
        }
    }
}

/// 模块自有弹层挂载点：登录 / 人机验证 WebView
@MainActor
struct AudioBookOverlayPresenter: View {
    @State private var showLogin = false
    @State private var loginURL: String = ""
    @State private var searchRequest = false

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
            .onReceive(NotificationCenter.default.publisher(for: .audiobookOpenSearch)) { _ in
                searchRequest = true
            }
    }
}
