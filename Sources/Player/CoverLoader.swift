import Foundation
import SwiftUI

/// 【v1.2.0】封面加载器：对齐 5.8.1 CoverScraper，彻底修复"封面不显示"。
/// 根因复盘：
///   1. 念音网等 guoguo 系书源的 bookDetail 不返回 coverUrl，封面只在搜索/分类页的 img.absUrl('src')。
///   2. 旧版有「永久失败缓存 failed Set」：一次 403/502 后永远不再重试，网络恢复也不显示。
///   3. Referer 只推导为封面自身域名，但 guoguo 系要求源站 Referer（www.nianyin.com）。
/// 本版修复：
///   - 失败改 TTL（30s）重试，不再永久拉黑。
///   - Referer 多候选：源 coverHeaders → 封面主域 → 站点根 → 不带 Referer，逐个尝试。
///   - 下载成功后写入本地文件缓存，跨页秒开。
final class CoverLoader: @unchecked Sendable {
    static let shared = CoverLoader()
    /// 日志回调（宿主注入，真机调试面板可见）
    static var onLog: ((String) -> Void)?

    private let lock = NSLock()
    private var dataDir: URL?
    private var inFlight: [String: Task<URL?, Never>] = [:]
    private var failedAt: [String: Date] = [:]   // key -> 最近失败时间（TTL 后重试）
    private let retryTTL: TimeInterval = 30

    func configure(dataDirectory: URL) {
        lock.lock(); dataDir = dataDirectory; lock.unlock()
    }

    /// 确保封面已下载到本地，返回 file:// URL；失败返回 nil（调用方显示占位图）。
    func ensureLocal(url: String, headers: [String: String]?) async -> URL? {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let u = URL(string: Self.percentEncode(trimmed)) else { return nil }
        let key = Self.stableKey(trimmed)
        lock.lock()
        let dir = dataDir
        if let t = failedAt[key], Date().timeIntervalSince(t) < retryTTL {
            lock.unlock()
            return nil
        }
        lock.unlock()

        let base = dir?.appendingPathComponent("cover_cache", isDirectory: true)
                   ?? FileManager.default.temporaryDirectory.appendingPathComponent("cover_cache", isDirectory: true)
        let ext = Self.extHint(from: u) ?? ".jpg"
        let file = base.appendingPathComponent(key + ext)
        // 已有有效缓存 → 直接返回（放宽门槛到 32B，兼容小缩略图）
        if FileManager.default.fileExists(atPath: file.path),
           let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 32 {
            return file
        }

        lock.lock()
        if let task = inFlight[key] {
            lock.unlock()
            return await task.value
        }
        let task = Task<URL?, Never> { [weak self] in
            guard let self else { return nil }
            return await self.download(url: u, headers: headers, to: file, key: key)
        }
        inFlight[key] = task
        lock.unlock()

        let result = await task.value
        lock.lock()
        inFlight[key] = nil
        if result == nil { failedAt[key] = Date() } else { failedAt[key] = nil }
        lock.unlock()
        return result
    }

    private func download(url: URL, headers: [String: String]?, to file: URL, key: String) async -> URL? {
        // 构造 Referer 候选（按优先级去重）：
        //   1) 书源 coverHeaders 提供的（guoguo 系 = https://www.nianyin.com/）
        //   2) 封面主域根（scheme://host/）
        //   3) 去掉img/oss子域后的注册域根（https://guoguo.org.cn/）
        //   4) 无 Referer（部分站点允许）
        var referers: [String] = []
        if let r = headers?["Referer"], !r.isEmpty { referers.append(r) }
        if let host = url.host, let scheme = url.scheme {
            referers.append("\(scheme)://\(host)/")
            let parts = host.split(separator: ".").map(String.init)
            if parts.count >= 2 {
                let reg = parts.suffix(2).joined(separator: ".")   // guoguo.org.cn → org.cn（够用兜底）
                referers.append("https://\(reg)/")
                referers.append("https://www.\(reg)/")
            }
        }
        referers.append("")
        var seen = Set<String>()
        referers = referers.filter { seen.insert($0).inserted }

        let desktopUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36"
        let mobileUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
        var attempt = 0
        for referer in referers {
            for ua in [desktopUA, mobileUA] {
                attempt += 1
                var req = URLRequest(url: url)
                req.httpMethod = "GET"
                req.timeoutInterval = 12
                req.setValue(ua, forHTTPHeaderField: "User-Agent")
                req.setValue("image/avif,image/webp,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
                // 透传源提供的其它 header（排除 Referer，下面按候选覆盖）
                for (k, v) in headers ?? [:] where k.lowercased() != "referer" {
                    req.setValue(v, forHTTPHeaderField: k)
                }
                if !referer.isEmpty { req.setValue(referer, forHTTPHeaderField: "Referer") }
                do {
                    let (data, resp) = try await URLSession.shared.data(for: req)
                    let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                    guard (status == 200 || status == 206), data.count > 32, Self.looksLikeImage(data) else { continue }
                    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try data.write(to: file, options: .atomic)
                    Self.onLog?("[封面] 成功 \(key.prefix(10)) \(data.count)B ref=\(referer.prefix(40)) 尝试\(attempt)次")
                    return file
                } catch {
                    continue
                }
            }
        }
        Self.onLog?("[封面] 失败 \(key.prefix(10)) url=\(url.absoluteString.prefix(80)) 共尝试\(attempt)次")
        return nil
    }

    private static func looksLikeImage(_ data: Data) -> Bool {
        let b = [UInt8](data.prefix(12))
        if b.count >= 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF { return true } // JPEG
        if b.count >= 8 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47 { return true } // PNG
        if b.count >= 12 && b[4] == 0x46 && b[5] == 0x49 && b[6] == 0x46 && b[7] == 0x54 { return true } // GIF
        if b.count >= 12 && String(decoding: b[4..<12], as: UTF8.self).contains("webp") { return true } // WebP
        return false
    }

    private static func extHint(from url: URL) -> String? {
        let e = url.pathExtension.lowercased()
        return ["jpg", "jpeg", "png", "gif", "webp"].contains(e) ? "." + e : nil
    }

    /// 只编码非 ASCII 字符，保留 URL 结构字符（:/?&=%）。
    private static func percentEncode(_ raw: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.insert("/")
        return raw.addingPercentEncoding(withAllowedCharacters: allowed) ?? raw
    }

    /// 稳定 hash（FNV-1a 64bit），同一 URL 跨进程得到相同文件名
    private static func stableKey(_ s: String) -> String {
        var h: UInt64 = 14695981039346656037
        for b in s.utf8 { h ^= UInt64(b); h &*= 1099511628211 }
        return String(format: "%016llx", h)
    }

    /// 缓存占用（MB）
    public var cacheUsageMB: Double {
        guard let dir = cacheDirectoryURL,
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for f in files {
            let size = (try? f.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            total += Int64(size)
        }
        return Double(total) / 1024 / 1024
    }

    public var cacheDirectoryURL: URL? {
        lock.lock(); defer { lock.unlock() }
        return dataDir?.appendingPathComponent("cover_cache", isDirectory: true)
    }

    public func clearCache() {
        guard let dir = cacheDirectoryURL else { return }
        try? FileManager.default.removeItem(at: dir)
        lock.lock(); failedAt.removeAll(); lock.unlock()
    }
}
