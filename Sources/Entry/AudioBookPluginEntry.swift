import Foundation
import GnoixPluginKit

/// 宿主通过 NSClassFromString("GnoixAudioBookPlugin") 找到插件入口。
/// 该类必须是 @objc 可见的 NSObject 子类，并实现 GnoixPluginEntryPoint。
@objc(GnoixAudioBookPlugin)
public final class AudioBookPluginEntry: NSObject, GnoixPluginEntryPoint {

    @MainActor
    public static func register() {
        // 只注入环境对象；模块本身按需懒实例化（不在这里构造，避免加载即占内存）。
        AudioBookRouterProxy.install()
        AudioBookModuleRegistrar.register(routing: AudioBookRouterProxy.shared)
    }
}

/// 模块不直接持有宿主真实路由。这里提供一个安全的代理：
/// 宿主在启动时把 GnoixRouterAccess.router 注入，代理转发过去；
/// 宿主尚未注入时降级为 no-op，避免插件加载失败。
@MainActor
final class AudioBookRouterProxy: NSObject, GnoixHostRouting {
    static let shared = AudioBookRouterProxy()

    /// 在宿主路由可用时挂接。返回是否已挂接成功（供入口记录日志）。
    @discardableResult
    static func install() -> Bool {
        // GnoixRouterAccess.router 由宿主在装配阶段注入。
        // 插件加载时机可能早于注入，因此用 lazy 重试而非强制依赖。
        return GnoixRouterAccess.router != nil
    }

    func requestSearch() { GnoixRouterAccess.requestSearch() }
    func requestHistory() { GnoixRouterAccess.requestHistory() }
    func requestSettings() { GnoixRouterAccess.requestSettings() }
    func contentDidLoad(moduleID: String) {
        // 由具体模块在视图 appear 时按 id 调用；这里仅透传给宿主。
        GnoixRouterAccess.router?.contentDidLoad(moduleID: moduleID)
    }
}
