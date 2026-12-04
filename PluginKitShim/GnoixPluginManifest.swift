//
//  GnoixPluginManifest.swift
//  来源：Gnoix 官方 PluginKit/Plugin（MIT）
//  此副本仅供独立编译检查；在 Gnoix 主工程内编译时以真实 GnoixPluginKit 为准。
//

import Foundation

public struct GnoixPluginManifest: Codable, Identifiable, Equatable {
    public let id: String
    public let name: String
    public let version: String
    public let apiVersion: Int
    public let entryClass: String
    public let binaryPath: String?
    public let author: String?
    public let details: String?
    public let updateURL: String?

    public init(id: String, name: String, version: String, apiVersion: Int, entryClass: String,
                binaryPath: String? = nil, author: String? = nil, details: String? = nil, updateURL: String? = nil) {
        self.id = id; self.name = name; self.version = version; self.apiVersion = apiVersion
        self.entryClass = entryClass; self.binaryPath = binaryPath; self.author = author
        self.details = details; self.updateURL = updateURL
    }
    enum CodingKeys: String, CodingKey {
        case id, name, version, apiVersion, entryClass, binaryPath, author, details, updateURL
    }
}
