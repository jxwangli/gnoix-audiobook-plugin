//
//  GnoixModule.swift
//  来源：Gnoix 官方 PluginKit/Contract（MIT）
//  此副本仅供独立编译检查；在 Gnoix 主工程内编译时以真实 GnoixPluginKit 为准。
//

import SwiftUI

public struct GnoixModuleDescriptor: Identifiable, Equatable {
    public let id: String
    public let title: String
    public let iconSystemName: String
    public let order: Int
    public let version: String
    public init(id: String, title: String, iconSystemName: String, order: Int, version: String = "1.0.0") {
        self.id = id; self.title = title; self.iconSystemName = iconSystemName; self.order = order; self.version = version
    }
}

public enum GnoixCapability: String, Hashable, CaseIterable {
    case jit
    case backgroundAudio
    case localNetwork
    case largeCache
}

@MainActor
public protocol GnoixModule: AnyObject {
    static var descriptor: GnoixModuleDescriptor { get }
    static var capabilities: Set<GnoixCapability> { get }
    func makeRootView(context: GnoixModuleContext) -> AnyView
    func makeSettingsView(context: GnoixModuleContext) -> AnyView?
    func moduleDidActivate()
    func moduleDidDeactivate()
    func moduleWillUnload()
}

public extension GnoixModule {
    static var capabilities: Set<GnoixCapability> { [] }
    func makeSettingsView(context: GnoixModuleContext) -> AnyView? { nil }
    func moduleDidActivate() {}
    func moduleDidDeactivate() {}
    func moduleWillUnload() {}
}

public protocol GnoixModuleFactory {
    static var descriptor: GnoixModuleDescriptor { get }
    static func makeModule() -> GnoixModule
}
