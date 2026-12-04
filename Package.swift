// swift-tools-version: 5.9
//
// 说明：Gnoix 官方并未把 GnoixPluginKit 发布为独立 SwiftPM 包，
// 官方插件（Video/Novel/Music/Reloc）都是在 Gnoix 主工程内一起编译的。
// 因此本工程的【推荐构建方式】是把 Sources/ 拷进 Gnoix 主工程的 AudioBookPlugin/ 目录，
// 用官方 scripts/build_plugins.sh 打包（详见 README.md）。
//
// 本 Package.swift 仅供【独立编译检查 / 单元测试】使用：
// 它会把 GnoixPluginKit 契约的本地副本编进来（见 PluginKitShim/），
// 用于在 Mac 上验证除宿主依赖外的代码能否通过 Swift 编译。
// 它产出的 framework 不能直接在 Gnoix 里加载（契约实现由宿主提供）。

import PackageDescription

let package = Package(
    name: "AudioBookPlugin",
    platforms: [.iOS(.v16)],
    products: [
        .library(name: "AudioBookPlugin", targets: ["AudioBookPlugin"])
    ],
    dependencies: [
        .package(url: "https://github.com/scinfu/SwiftSoup.git", from: "2.6.0"),
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", from: "0.9.19")
    ],
    targets: [
        .target(
            name: "AudioBookPlugin",
            dependencies: ["SwiftSoup", "ZIPFoundation", "GnoixPluginKit"],
            path: "Sources",
            swiftSettings: [.unsafeFlags(["-enable-library-evolution"])]
        ),
        // 本地契约副本，module 名与真实 SDK 一致，供 `import GnoixPluginKit` 使用
        .target(name: "GnoixPluginKit", path: "PluginKitShim")
    ]
)
