//
//  GnoixPluginEntryPoint.swift
//  来源：Gnoix 官方 PluginKit/Plugin（MIT）
//  此副本仅供独立编译检查；在 Gnoix 主工程内编译时以真实 GnoixPluginKit 为准。
//

import Foundation

@objc(GnoixPluginEntryPoint)
@MainActor
public protocol GnoixPluginEntryPoint: AnyObject {
    static func register()
}

public enum GnoixPluginLoadOutcome: Equatable {
    case loaded(moduleID: String, name: String)
    case skipped(String)
    case failed(String)
    public var isLoaded: Bool { if case .loaded = self { return true }; return false }
    public var description: String {
        switch self {
        case .loaded(let id, let name): return "✅ 已加载插件 \(name)（\(id)）"
        case .skipped(let reason): return "⏭ 跳过插件：\(reason)"
        case .failed(let error): return "❌ 插件加载失败：\(error)"
        }
    }
}
