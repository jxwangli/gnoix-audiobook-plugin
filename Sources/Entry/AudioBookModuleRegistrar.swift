import SwiftUI
import GnoixPluginKit

/// 听书模块自注册器。注册顺序 45：位于视频(10)/小说(20)/音乐(30) 之后、定位(40) 之后。
@MainActor
public enum AudioBookModuleRegistrar: GnoixModuleRegistrar {

    public static var registrationOrder: Int { 45 }

    public static func register(routing: GnoixHostRouting) {
        guard !ModuleRegistry.shared.contains(id: AudioBookModule.moduleID) else { return }

        let module = AudioBookModule()
        ModuleRegistry.shared.register(
            RegisteredModule(
                descriptor: AudioBookModule.descriptor,
                capabilities: AudioBookModule.capabilities,
                makeModule: { module }
            )
        )

        // 模块自有弹层（登录/验证 WebView）由宿主统一挂载。
        ModuleRegistry.shared.registerSurface(
            AudioBookSurfaceProvider.shared,
            for: AudioBookModule.moduleID
        )

        // 模块提供的环境对象（源注册表、播放器、插件管理器）交给宿主注入 SwiftUI 环境。
        ModuleRegistry.shared.registerEnvironment(
            AudioBookEnvironmentProvider.shared,
            for: AudioBookModule.moduleID
        )

        // 设置页入口：源插件管理 + 缓存清理。
        ModuleSettingsRegistry.shared.register(
            ModuleSettingsEntry(
                moduleID: AudioBookModule.moduleID,
                title: "听书源",
                iconSystemName: "headphones.circle",
                tintColor: .orange,
                destination: { AnyView(AudioBookSettingsView()) }
            )
        )
    }
}
