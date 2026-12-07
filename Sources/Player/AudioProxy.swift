import Foundation
import Network
import AVFoundation

/// 【v1.2.0】本地音频代理（仅监听 127.0.0.1）
///
/// 背景：AVPlayer 传自定义请求头只能用苹果私有 API `AVURLAssetHTTPHeaderFieldsKey`，
/// 真机 iOS 上被忽略，导致需要 Referer 防盗链的站点（念音网/有听网 guoguo 系）无法播放。
///
/// 方案（对齐 ssts 官方 AudioProxy.cs）：播放器播放本地地址 http://127.0.0.1:port/token.m4a，
/// 本代理用公开 API URLSession 转发到真实音频地址，附带 UA / Referer / Cookie，
/// 并把 Range 请求透传，支持 AVPlayer 拖动进度。
final class AudioProxy {

    static let shared = AudioProxy()

    /// 日志回调（由宿主注入，便于真机日志面板验证代理状态）
    static var onLog: ((String) -> Void)?

    private var listener: NWListener?
    private var port: UInt16 = 0
    private let readySemaphore = DispatchSemaphore(value: 0)
    private let queue = DispatchQueue(label: "audiobook.proxy", qos: .userInitiated)
    private let lock = NSLock()

    /// token -> 目标（真实音频地址 + 请求头）
    private var routes: [String: (url: String, headers: [String: String])] = [:]
    private var routeOrder: [String] = []   // 按注册顺序记录，便于淘汰最老的
    private var counter: Int = 0

    private init() { start() }

    // MARK: - 生命周期

    private func start() {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: NWEndpoint.Host("127.0.0.1"), port: .any)
        // 拒绝外部连接：仅本机
        params.allowLocalEndpointReuse = true
        guard let l = try? NWListener(using: params) else { return }
        l.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
        l.stateUpdateHandler = { [weak self] state in
            if case .ready = state, let p = l.port {
                self?.lock.lock(); self?.port = p.rawValue; self?.lock.unlock()
                self?.readySemaphore.signal()
                let line = "[音频代理] 已启动 127.0.0.1:\(p.rawValue)"
                NSLog(line)
                AudioProxy.onLog?(line)
            }
        }
        l.start(queue: queue)
        self.listener = l
    }

    /// 注册一个真实音频地址，返回给 AVPlayer 播放的本地地址。
    /// - Parameters:
    ///   - url: 真实音频地址
    ///   - headers: 需要附加的请求头（如 Referer）
    ///   - ext: URL 路径扩展名（.m4a/.mp3），AVPlayer 需要它判断内容类型
    func register(url: String, headers: [String: String]?, ext: String = ".m4a") -> String {
        // 首次调用可能与 listener ready 竞态：等端口就绪（最多 2 秒），避免生成 :0 地址
        lock.lock(); let p0 = port; lock.unlock()
        if p0 == 0 { _ = readySemaphore.wait(timeout: .now() + 2) }
        lock.lock()
        counter += 1
        let token = "t\(counter)\(ext.hasPrefix(".") ? ext : "." + ext)"
        // 只保留最近 8 条路由，按注册顺序淘汰最老的
        while routeOrder.count >= 8, let oldest = routeOrder.first {
            routes.removeValue(forKey: oldest)
            routeOrder.removeFirst()
        }
        routes[token] = (url, headers ?? [:])
        routeOrder.append(token)
        let p = port
        lock.unlock()
        return "http://127.0.0.1:\(p)/\(token)"
    }

    // MARK: - 连接处理

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        readRequest(connection, accumulated: Data())
    }

    private func readRequest(_ conn: NWConnection, accumulated: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { conn.cancel(); return }
            var buf = accumulated
            if let data { buf.append(data) }
            // 以 \r\n\r\n 作为 HTTP 请求头结束标志
            if let headerEnd = Self.findHeaderEnd(buf) {
                self.respond(conn, header: buf.prefix(headerEnd), body: Data())
            } else if isComplete || error != nil {
                conn.cancel()
            } else {
                self.readRequest(conn, accumulated: buf)
            }
        }
    }

    private static func findHeaderEnd(_ data: Data) -> Int? {
        let needle = [UInt8]("\r\n\r\n".utf8)
        let bytes = [UInt8](data)
        guard bytes.count >= needle.count else { return nil }
        for i in 0...(bytes.count - needle.count) {
            if Array(bytes[i..<(i + needle.count)]) == needle { return i + needle.count }
        }
        return nil
    }

    private func respond(_ conn: NWConnection, header: Data, body: Data) {
        let text = String(data: header, encoding: .utf8) ?? ""
        let lines = text.split(separator: "\r\n")
        let first = lines.first ?? ""
        // GET /t1.m4a HTTP/1.1
        let parts = first.split(separator: " ")
        guard parts.count >= 2, let path = parts.dropFirst().first else { conn.cancel(); return }
        let token = String(path).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                          .components(separatedBy: "?").first ?? ""

        var range: String? = nil
        for line in lines.dropFirst() {
            if line.lowercased().hasPrefix("range:") {
                range = String(line.split(separator: ":", maxSplits: 1).dropFirst().first ?? "").trimmingCharacters(in: .whitespaces)
            }
        }

        lock.lock(); let route = routes[token]; lock.unlock()
        guard let route else {
            send(conn, status: "404 Not Found", headers: ["Content-Type": "text/plain"], body: Data("not found".utf8))
            return
        }
        forward(conn, route: route, range: range)
    }

    // MARK: - 转发到真实音频地址

    /// 只编码非 ASCII（中文）与空格等非法字符，保留 : / ? & = % 等 URL 结构字符。
    /// 念音网音频地址含中文（…/15-无敌剑域-有声的紫襟/0001.m4a），
    /// 裸中文交给 URLSession 可能请求失败，必须显式 percent 编码。
    private static func percentEncode(_ raw: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.insert("/")   // 路径分隔符
        allowed.remove("+")   // '+' 在 URL 中有歧义，编码掉更安全
        return raw.addingPercentEncoding(withAllowedCharacters: allowed) ?? raw
    }

    private func forward(_ conn: NWConnection, route: (url: String, headers: [String: String]), range: String?) {
        let encoded = Self.percentEncode(route.url)
        guard let url = URL(string: encoded) else {
            AudioProxy.onLog?("[音频代理] URL编码失败 \(String(route.url.prefix(80)))")
            send(conn, status: "502 Bad Gateway", headers: ["Content-Type": "text/plain"], body: Data("bad url".utf8))
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36",
                     forHTTPHeaderField: "User-Agent")
        req.setValue("*/*", forHTTPHeaderField: "Accept")
        if let range { req.setValue(range, forHTTPHeaderField: "Range") }
        for (k, v) in route.headers {
            req.setValue(v, forHTTPHeaderField: k)   // 公开 API：Referer 等正常附加
        }

        URLSession.shared.dataTask(with: req) { [weak self] data, resp, error in
            guard let self else { conn.cancel(); return }
            let http = resp as? HTTPURLResponse
            let status = http?.statusCode ?? 502
            if let error {
                NSLog("[音频代理] 转发失败 \(error.localizedDescription)")
                self.send(conn, status: "502 Bad Gateway", headers: ["Content-Type": "text/plain"], body: Data("forward error".utf8))
                return
            }
            AudioProxy.onLog?("[音频代理] 转发 HTTP\(status) \(data?.count ?? 0)B referer=\(route.headers["Referer"] ?? "无")")
            var respHeaders: [String: String] = [:]
            respHeaders["Content-Type"] = http?.allHeaderFields["Content-Type"] as? String ?? "audio/mpeg"
            if let cr = http?.allHeaderFields["Content-Range"] as? String { respHeaders["Content-Range"] = cr }
            if let ar = http?.allHeaderFields["Accept-Ranges"] as? String { respHeaders["Accept-Ranges"] = ar }
            respHeaders["Access-Control-Allow-Origin"] = "*"
            self.send(conn, status: status == 206 ? "206 Partial Content" : "\(status) OK",
                      headers: respHeaders, body: data ?? Data())
        }.resume()
    }

    private func send(_ conn: NWConnection, status: String, headers: [String: String], body: Data) {
        var head = "HTTP/1.1 \(status)\r\n"
        for (k, v) in headers { head += "\(k): \(v)\r\n" }
        head += "Content-Length: \(body.count)\r\n"
        head += "Connection: close\r\n\r\n"
        var payload = Data(head.utf8)
        payload.append(body)
        conn.send(content: payload, completion: .contentProcessed { _ in conn.cancel() })
    }
}
