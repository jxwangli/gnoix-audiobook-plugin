import Foundation

/// 【v1.5.0】单个已下载音频文件（供下载管理页展示）
public struct CachedAudioFile: Identifiable, Hashable {
    public var id: String { fileName }
    public let fileName: String
    public let sizeBytes: Int64
    public let date: Date

    public init(fileName: String, sizeBytes: Int64, date: Date) {
        self.fileName = fileName
        self.sizeBytes = sizeBytes
        self.date = date
    }
}

/// 【v1.3.0】本地音频文件缓存（对齐官方 ssts 5.8.1 的 RangelessLoader 思路）
///
/// 为什么放弃本地 HTTP 代理：
///   念音网等 guoguo 系音频要求 Referer 防盗链，AVPlayer 无法用公开 API 传 header。
///   v1.2.x 用 127.0.0.1 裸代理转发，真机实测 AVPlayer 只发 `Range: bytes=0-1` 探测，
///   服务端返回 `Accept-Ranges: None` + 2 字节，AVPlayer 拿到 2B 后不再请求 → 无声。
///
/// 本方案：
///   用 URLSession 公开 API 带 Referer/UA 把整段音频下载到本地文件（实测 3.9MB 约 0.96s），
///   AVPlayer 直接播 file:// 本地地址——无需 header、无需 Range、无私有 API，最稳。
///   同时按 URL 稳定 hash 缓存，切回来秒开；并发 single-flight 去重，避免重复下载。
final class AudioFileCache: @unchecked Sendable {

    static let shared = AudioFileCache()
    /// 日志回调（宿主注入，便于真机日志面板验证）
    static var onLog: ((String) -> Void)?
    /// 【v1.7.0】缓存上限（字节，0=不限），由设置在启动时注入
    static var limitBytes: Int64 = 0

    private let lock = NSLock()
    private var dataDir: URL?
    private var inFlight: [String: Task<URL?, Never>] = [:]
    private var failedAt: [String: Date] = [:]

    func configure(dataDirectory: URL) {
        lock.lock(); dataDir = dataDirectory; lock.unlock()
    }

    /// 确保音频已下载到本地，返回 file:// URL。命中缓存秒回；并发同 URL 只下一次。
    func ensureLocalFile(url: String, headers: [String: String]?, ext: String) async -> URL? {
        let key = Self.stableKey(url)
        lock.lock()
        let dir = dataDir
        lock.unlock()
        let base = dir?.appendingPathComponent("audio_cache", isDirectory: true)
                   ?? FileManager.default.temporaryDirectory.appendingPathComponent("audio_cache", isDirectory: true)
        let file = base.appendingPathComponent(key + (ext.hasPrefix(".") ? ext : "." + ext))

        // 1. 已有有效本地文件 → 直接返回
        if Self.validFile(file) {
            Self.onLog?("[音频缓存] 命中本地文件 \(key.prefix(10))")
            return file
        }

        // 2. single-flight：并发同 URL 复用同一个下载 Task（await 非阻塞）
        lock.lock()
        if let task = inFlight[key] {
            lock.unlock()
            Self.onLog?("[音频缓存] 等待下载中 \(key.prefix(10))")
            return await task.value
        }
        if let t = failedAt[key], Date().timeIntervalSince(t) < 15 {
            lock.unlock()
            Self.onLog?("[音频缓存] 近期失败，跳过重试")
            return nil
        }
        let task = Task<URL?, Never> { [weak self] in
            guard let self else { return nil }
            return await self.download(url: url, headers: headers, to: file)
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

    // MARK: - 下载

    private func download(url: String, headers: [String: String]?, to file: URL) async -> URL? {
        let encoded = Self.percentEncode(url)
        guard let u = URL(string: encoded) else {
            Self.onLog?("[音频缓存] URL编码失败 \(String(url.prefix(80)))")
            return nil
        }
        var req = URLRequest(url: u)
        req.httpMethod = "GET"
        req.setValue("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36",
                     forHTTPHeaderField: "User-Agent")
        req.setValue("*/*", forHTTPHeaderField: "Accept")
        for (k, v) in headers ?? [:] { req.setValue(v, forHTTPHeaderField: k) }

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            Self.onLog?("[音频缓存] 下载 HTTP\(status) \(data.count)B")
            guard (status == 200 || status == 206), data.count > 1024, Self.looksLikeAudio(data) else {
                Self.onLog?("[音频缓存] 数据无效，放弃")
                return nil
            }
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let tmp = file.appendingPathExtension("part")
            try data.write(to: tmp, options: .atomic)
            try? FileManager.default.removeItem(at: file)
            try FileManager.default.moveItem(at: tmp, to: file)
            Self.onLog?("[音频缓存] 已保存 \(data.count / 1024)KB -> \(file.lastPathComponent)")
            Self.enforceLimitIfNeeded(except: file)
            return file
        } catch {
            Self.onLog?("[音频缓存] 下载失败 \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: - 下载管理（对齐 5.8.1 Downloads）

    /// 缓存目录（供下载管理页展示）
    public var cacheDirectoryURL: URL? {
        lock.lock(); defer { lock.unlock() }
        return dataDir?.appendingPathComponent("audio_cache", isDirectory: true)
    }

    /// 列出已下载（缓存）的音频文件
    public func cachedFiles() -> [CachedAudioFile] {
        guard let base = cacheDirectoryURL,
              let names = try? FileManager.default.contentsOfDirectory(atPath: base.path) else { return [] }
        var result: [CachedAudioFile] = []
        for name in names {
            let file = base.appendingPathComponent(name)
            guard let attrs = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                  let size = attrs.fileSize, size > 1024 else { continue }
            result.append(CachedAudioFile(fileName: name,
                                          sizeBytes: Int64(size),
                                          date: attrs.contentModificationDate ?? Date()))
        }
        return result.sorted { $0.date > $1.date }
    }

    /// 删除单个缓存文件
    @discardableResult
    public func removeCachedFile(fileName: String) -> Bool {
        guard let base = cacheDirectoryURL else { return false }
        let file = base.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: file.path) else { return false }
        return (try? FileManager.default.removeItem(at: file)) != nil
    }

    /// 清空缓存目录
    @discardableResult
    public func clearAllCachedFiles() -> Int {
        guard let base = cacheDirectoryURL else { return 0 }
        let files = cachedFiles()
        for f in files { try? FileManager.default.removeItem(at: base.appendingPathComponent(f.fileName)) }
        return files.count
    }

    /// 【v1.7.0】缓存超限时删除最旧文件（保留 except），直到总量低于上限
    private static func enforceLimitIfNeeded(except keep: URL) {
        guard limitBytes > 0, let base = shared.cacheDirectoryURL else { return }
        let files = shared.cachedFiles().filter { $0.fileName != keep.lastPathComponent }
        var total = files.reduce(Int64(0)) { $0 + $1.sizeBytes }
        guard total > limitBytes else { return }
        // cachedFiles 已按日期倒序（最新在前），从尾部（最旧）开始删
        for f in files.reversed() {
            if total <= limitBytes { break }
            try? FileManager.default.removeItem(at: base.appendingPathComponent(f.fileName))
            total -= f.sizeBytes
            onLog?("[音频缓存] 超过上限，清理旧文件 \(f.fileName.prefix(10))")
        }
    }

    // MARK: - 工具

    private static func validFile(_ file: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: file.path),
              let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return false }
        return size > 1024
    }

    /// 校验是否为真实音频（M4A 头部含 ftyp，MP3 以 ID3 或 0xFFFB 帧同步开头）
    private static func looksLikeAudio(_ data: Data) -> Bool {
        let n = min(data.count, 12)
        let head = data.prefix(n)
        if head.count >= 8, let s = String(data: head, encoding: .ascii), s.contains("ftyp") { return true }
        let b = [UInt8](head)
        if b.count >= 2 && b[0] == 0xFF && (b[1] & 0xE0) == 0xE0 { return true } // MP3 帧同步
        if b.count >= 3 && b[0] == 0x49 && b[1] == 0x44 && b[2] == 0x33 { return true } // ID3
        return false
    }

    /// 只编码非 ASCII（中文）与空格等非法字符，保留 : / ? & = % 等 URL 结构字符
    private static func percentEncode(_ raw: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.insert("/")
        allowed.remove("+")
        return raw.addingPercentEncoding(withAllowedCharacters: allowed) ?? raw
    }

    /// 稳定 hash（FNV-1a 64bit），同一 URL 跨进程得到相同文件名
    private static func stableKey(_ s: String) -> String {
        var h: UInt64 = 14695981039346656037
        for b in s.utf8 { h ^= UInt64(b); h &*= 1099511628211 }
        return String(format: "%016llx", h)
    }
}
