import Foundation
import ZIPFoundation
import GnoixPluginKit

/// ssts ZIP 插件包结构：
/// MySources.zip
///   ├─ manifest.json   { name, version, author, description, scripts: [...] }
///   ├─ common.js
///   └─ sites.js
/// 无 manifest.json 时按文件名顺序执行包里所有 .js。
public struct SstsPluginPackage {
    public let name: String
    public let version: String
    public let author: String
    public let pluginDescription: String
    public let scripts: [(name: String, code: String)]
}

public enum PluginLoadError: LocalizedError {
    case unzipFailed(String)
    case invalidManifest(String)
    case noScripts

    public var errorDescription: String? {
        switch self {
        case .unzipFailed(let s): return "解压失败: \(s)"
        case .invalidManifest(let s): return "清单无效: \(s)"
        case .noScripts: return "插件包中没有找到 .js 脚本"
        }
    }
}

public final class SstsPluginLoader {

    /// 从 zip 文件 URL 加载插件包
    public static func load(from zipURL: URL, logger: GnoixLogging? = nil) throws -> SstsPluginPackage {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("ssts-plugin-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }

        do {
            try fm.unzipItem(at: zipURL, to: temp)
        } catch {
            throw PluginLoadError.unzipFailed(error.localizedDescription)
        }

        return try parseDirectory(temp, logger: logger)
    }

    /// 从已解压的目录解析（也支持用户直接放入「文件 App」的解压目录）
    public static func load(directory: URL, logger: GnoixLogging? = nil) throws -> SstsPluginPackage {
        try parseDirectory(directory, logger: logger)
    }

    private static func parseDirectory(_ root: URL, logger: GnoixLogging?) throws -> SstsPluginPackage {
        let fm = FileManager.default
        // 兼容「zip 里多套一层同名目录」的情况
        var base = root
        let contents = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        if contents.count == 1, let only = contents.first,
           (try? only.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            base = only
        }

        // 找 manifest.json（可能在子目录里）
        let manifestURL = findFile(named: "manifest.json", in: base)
            ?? findFile(named: "manifest.json", in: root)

        var name = base.lastPathComponent
        var version = "1.0.0"
        var author = ""
        var desc = ""
        var scriptNames: [String]?

        if let murl = manifestURL,
           let data = try? Data(contentsOf: murl),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            name = json["name"] as? String ?? name
            version = json["version"] as? String ?? version
            author = json["author"] as? String ?? ""
            desc = json["description"] as? String ?? ""
            if let arr = json["scripts"] as? [String] { scriptNames = arr }
        } else if manifestURL != nil {
            throw PluginLoadError.invalidManifest("manifest.json 无法解析")
        }

        // 收集 .js 文件
        let jsFiles = allFiles(in: base).filter { $0.pathExtension.lowercased() == "js" }
        guard !jsFiles.isEmpty else { throw PluginLoadError.noScripts }

        let ordered: [URL]
        if let names = scriptNames {
            ordered = names.compactMap { n in jsFiles.first { $0.lastPathComponent == n } }
        } else {
            ordered = jsFiles.sorted { $0.lastPathComponent < $1.lastPathComponent }
        }

        var scripts: [(name: String, code: String)] = []
        for url in ordered {
            let code = (try? String(contentsOf: url, encoding: .utf8))
                ?? (try? String(contentsOf: url, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))))
                ?? ""
            scripts.append((url.lastPathComponent, code))
        }

        logger?.log("加载插件 \(name) v\(version)，脚本 \(scripts.count) 个", level: .info, tag: "听书")
        return SstsPluginPackage(name: name, version: version, author: author,
                                 pluginDescription: desc, scripts: scripts)
    }

    private static func findFile(named name: String, in dir: URL) -> URL? {
        let fm = FileManager.default
        let direct = dir.appendingPathComponent(name)
        if fm.fileExists(atPath: direct.path) { return direct }
        return allFiles(in: dir).first { $0.lastPathComponent == name }
    }

    private static func allFiles(in dir: URL) -> [URL] {
        let fm = FileManager.default
        var result: [URL] = []
        guard let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: nil) else { return result }
        for case let url as URL in enumerator {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue {
                result.append(url)
            }
        }
        return result
    }
}
