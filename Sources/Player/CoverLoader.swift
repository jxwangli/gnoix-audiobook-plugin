import Foundation
import SwiftUI

/// 【v1.6.0】封面加载器：对齐 5.8.1 CoverScraper。
/// 5.7 源脚本的封面普遍带防盗链 Referer（coverHeaders），AsyncImage 不带 header 会全部失败显示占位图。
/// 本加载器用 URLSession 带 header 下载封面到缓存目录，返回 file:// URL 供原生视图显示。
final class CoverLoader: @unchecked Sendable {
    static let shared = CoverLoader()

    private let lock = NSLock()
    private var dataDir: URL?
    private var inFlight: [String: Task<URL?, Never>] = [:]
    private var failed: Set<String> = []

    func configure(dataDirectory: URL) {
        lock.lock(); dataDir = dataDirectory; lock.unlock()
    }

    /// 确保封面已下载到本地，返回 file:// URL；失败返回 nil（调用方显示占位图）。
    func ensureLocal(url: String, headers: [String: String]?) async -> URL? {
        guard !url.isEmpty, let u = URL(string: Self.percentEncode(url)) else { return nil }
        let key = Self.stableKey(url)
        lock.lock()
        let dir = dataDir
        if failed.contains(key) { lock.unlock(); return nil }
        let base = dir?.appendingPathComponent("cover_cache", isDirectory: true)
                   ?? FileManager.default.temporaryDirectory.appendingPathComponent("cover_cache", isDirectory: true)
        lock.unlock()

        let ext = Self.extHint(from: u) ?? ".jpg"
        let file = base.appendingPathComponent(key + ext)
        if FileManager.default.fileExists(atPath: file.path),
           let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 100 {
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
        if result == nil { failed.insert(key) }
        lock.unlock()
        return result
    }

    private func download(url: URL, headers: [String: String]?, to file: URL, key: String) async -> URL? {
        // 【v1.1.0】防盗链兜底：5.7 系书源普遍没有 coverHeaders 方法，返回 nil，
        // 导致封面请求无 Referer 被站点 403。这里自动从封面地址推导 Referer
        // (scheme://host/)，覆盖绝大多数「本域图片只允许本域引用」的站点。
        var finalHeaders = headers ?? [:]
        if finalHeaders["Referer"] == nil, let scheme = url.scheme, let host = url.host {
            finalHeaders["Referer"] = "\(scheme)://\(host)/"
        }
        let desktopUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36"
        let mobileUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
        // 依次尝试：桌面 UA → 移动 UA，任一成功即缓存返回。
        for ua in [desktopUA, mobileUA] {
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.timeoutInterval = 15
            req.setValue(ua, forHTTPHeaderField: "User-Agent")
            req.setValue("image/avif,image/webp,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
            for (k, v) in finalHeaders { req.setValue(v, forHTTPHeaderField: k) }
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                // 【v1.1.0】放宽体积门槛：小缩略图可能不足 100 字节，只要能识别为图片即可。
                guard (status == 200 || status == 206), data.count > 32, Self.looksLikeImage(data) else { continue }
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: file, options: .atomic)
                return file
            } catch {
                continue
            }
        }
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

    private static func percentEncode(_ raw: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.insert("/")
        return raw.addingPercentEncoding(withAllowedCharacters: allowed) ?? raw
    }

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
        lock.lock(); failed.removeAll(); lock.unlock()
    }
}
