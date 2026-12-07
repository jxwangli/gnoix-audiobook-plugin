import Foundation
import JavaScriptCore
import SwiftSoup
import CommonCrypto
import GnoixPluginKit

/// ssts 宿主能力兼容层：实现 this.host.* 的全部方法。
/// ssts 的 API 大多是同步阻塞式的（getString(url) 直接返回字符串），
/// 而 iOS 原生网络是异步的——这里用 DispatchSemaphore 把异步转成同步，
/// 让现有 ssts 源脚本零修改运行。注意：这些方法运行在 JS 专用的后台 serial queue，
/// UI 线程不会被阻塞（调用方通过 JSEngine 的 async 包装切换）。
public final class SSTSHostBridge: NSObject, @unchecked Sendable {

    private let moduleID: String
    private let dataDirectory: URL
    private let cacheDirectory: URL
    private weak var context: JSContext?
    private let preferences: GnoixPreferencesProviding
    private let logger: GnoixLogging

    /// 所有请求共享 Cookie 存储（对齐 ssts「Cookie 是共享的」语义）
    private let cookieStore = HTTPCookieStorage.shared
    private let session: URLSession
    private let jsQueue: DispatchQueue

    /// 日志/进度/toast 回调给 UI 层
    public var onLog: ((String) -> Void)?
    public var onToast: ((String) -> Void)?
    public var onProgress: ((String?) -> Void)?

    private var mobileUA: String {
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
    }
    private var desktopUA: String {
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
    }

    init(moduleID: String, dataDirectory: URL, cacheDirectory: URL,
         preferences: GnoixPreferencesProviding, logger: GnoixLogging,
         context: JSContext, jsQueue: DispatchQueue) {
        self.moduleID = moduleID
        self.dataDirectory = dataDirectory
        self.cacheDirectory = cacheDirectory
        self.preferences = preferences
        self.logger = logger
        self.context = context
        self.jsQueue = jsQueue
        let cfg = URLSessionConfiguration.default
        cfg.httpCookieStorage = cookieStore
        cfg.httpCookieAcceptPolicy = .always
        cfg.urlCache = URLCache(memoryCapacity: 8 * 1024 * 1024, diskCapacity: 32 * 1024 * 1024, diskPath: nil)
        self.session = URLSession(configuration: cfg)
    }

    // MARK: - 注入到 JSContext

    /// 把 host 对象挂到 JS 全局，源脚本通过 this.host 访问。
    func install(into context: JSContext) {
        let host = JSValue(newObjectIn: context)!

        host.setObject(makeGetString(), forKeyedSubscript: "getString" as NSString)
        host.setObject(makeGetHtml(), forKeyedSubscript: "getHtml" as NSString)
        host.setObject(makeGetJson(), forKeyedSubscript: "getJson" as NSString)
        host.setObject(makeFetch(), forKeyedSubscript: "fetch" as NSString)
        host.setObject(makeStatus(), forKeyedSubscript: "status" as NSString)
        host.setObject(makeFinalUrl(), forKeyedSubscript: "finalUrl" as NSString)
        host.setObject(makeParseHtml(), forKeyedSubscript: "parseHtml" as NSString)
        host.setObject(makeGetStrings(), forKeyedSubscript: "getStrings" as NSString)
        host.setObject(makeRender(), forKeyedSubscript: "render" as NSString)
        host.setObject(makeSniff(), forKeyedSubscript: "sniff" as NSString)
        host.setObject(makeAesEcbDecrypt(), forKeyedSubscript: "aesEcbDecrypt" as NSString)
        host.setObject(makeCookies(), forKeyedSubscript: "cookies" as NSString)
        host.setObject(makeGetPref(), forKeyedSubscript: "getPref" as NSString)
        host.setObject(makeSetPref(), forKeyedSubscript: "setPref" as NSString)
        host.setObject(makeToast(), forKeyedSubscript: "toast" as NSString)
        host.setObject(makeLog(), forKeyedSubscript: "log" as NSString)
        host.setObject(makeProgress(), forKeyedSubscript: "progress" as NSString)
        host.setObject(makeSleep(), forKeyedSubscript: "sleep" as NSString)
        host.setObject(makeReadCache(), forKeyedSubscript: "readCache" as NSString)
        host.setObject(makeWriteCache(), forKeyedSubscript: "writeCache" as NSString)
        host.setObject(makeCacheAge(), forKeyedSubscript: "cacheAge" as NSString)
        host.setObject(makeUserAgent(), forKeyedSubscript: "userAgent" as NSString)
        // ShunSources 书源额外依赖的宿主能力
        host.setObject(makeUUID(), forKeyedSubscript: "uuid" as NSString)
        host.setObject(makeWebViewUA(), forKeyedSubscript: "webViewUA" as NSString)
        host.setObject(makeHtmlDecode(), forKeyedSubscript: "htmlDecode" as NSString)
        host.setObject(makeMD5(), forKeyedSubscript: "md5" as NSString)
        host.setObject(makeBase64Decode(), forKeyedSubscript: "base64Decode" as NSString)
        host.setObject(makeBase64Encode(), forKeyedSubscript: "base64Encode" as NSString)
        host.setObject(true, forKeyedSubscript: "playsAnyDownload" as NSString)

        context.setObject(host, forKeyedSubscript: "host" as NSString)
        // 部分源脚本直接用全局 host（而非 this.host），两者都支持
        context.setObject(host, forKeyedSubscript: "this.host" as NSString)
    }

    // MARK: - 网络请求核心

    private struct HTTPResult {
        var data: Data
        var status: Int
        var text: String
        var finalURL: String
    }

    /// options 从 JS 对象解析成字典
    private func parseOptions(_ value: JSValue?) -> [String: Any] {
        guard let value, !value.isUndefined, !value.isNull, value.isObject else { return [:] }
        var result: [String: Any] = [:]
        for key in ["desktop", "method", "body", "contentType", "encoding", "timeout"] {
            let v = value.objectForKeyedSubscript(key)
            if let v, !v.isUndefined {
                if key == "desktop" { result[key] = v.toBool() }
                else if key == "timeout" { result[key] = v.toInt32() }
                else { result[key] = v.toString() }
            }
        }
        if let headers = value.objectForKeyedSubscript("headers"), headers.isObject,
           let ctx = context {
            var h: [String: String] = [:]
            // 用 IIFE 取出对象的 key 列表（避免 evaluateScript 里访问不存在的 arguments）
            let keysFn = ctx.evaluateScript("(function(o){return Object.keys(o);})")
            let keys = keysFn?.call(withArguments: [headers])
            let count = keys?.toArray()?.count ?? 0
            for i in 0..<count {
                guard let k = keys?.objectAtIndexedSubscript(i)?.toString(),
                      let v = headers.objectForKeyedSubscript(k)?.toString() else { continue }
                h[k] = v
            }
            result["headers"] = h
        }
        return result
    }

    /// 统一请求入口。关键兼容：ssts 书源常把 categoryMenus/search 写死 desktop=true，
    /// 但国内站点（念音网 nianyin.com、乐听吧 leting8.com 等）对桌面 UA 返回 403/反爬页，
    /// 导致抓到空 HTML → .nav 等选择器取不到 → 发现页分类与书籍全空、搜索无结果。
    /// 原版独立 App 能正常出数据，因其桌面请求未被封或会自动回退。
    /// 这里在 desktop 请求不可用时自动用 mobile UA 重试一次，零侵入书源脚本。
    private func request(url: String, options: [String: Any], followRedirects: Bool = true) -> HTTPResult {
        let desktop = options["desktop"] as? Bool ?? false
        var result = requestOnce(url: url, options: options)
        if desktop && !requestUsable(result) {
            var mobileOptions = options
            mobileOptions["desktop"] = false
            let retry = requestOnce(url: url, options: mobileOptions)
            if requestUsable(retry) {
                onLog?("[UA回退] \(url) 桌面\(result.status)→移动\(retry.status)")
                result = retry
            }
        }
        return result
    }

    /// 判断一次请求结果是否可用：非 2xx、空内容、典型反爬页均视为不可用，触发 UA 回退。
    private func requestUsable(_ r: HTTPResult) -> Bool {
        guard r.status >= 200 && r.status < 300 else { return false }
        let t = r.text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if t.isEmpty || t.contains("403 forbidden") || t.contains("access denied")
            || t.contains("访问被拒绝") { return false }
        return true
    }

    private func requestOnce(url: String, options: [String: Any]) -> HTTPResult {
        var result = HTTPResult(data: Data(), status: 0, text: "", finalURL: url)
        guard let requestURL = URL(string: url) else { return result }
        var req = URLRequest(url: requestURL)
        req.httpMethod = (options["method"] as? String) ?? "GET"
        req.timeoutInterval = TimeInterval((options["timeout"] as? Int32).map { Double($0) } ?? 20)
        let desktop = options["desktop"] as? Bool ?? false
        req.setValue(desktop ? desktopUA : mobileUA, forHTTPHeaderField: "User-Agent")
        if let headers = options["headers"] as? [String: String] {
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        }
        if let body = options["body"] as? String {
            req.httpBody = body.data(using: .utf8)
            let ct = options["contentType"] as? String ?? "application/x-www-form-urlencoded"
            req.setValue(ct, forHTTPHeaderField: "Content-Type")
        }

        let sema = DispatchSemaphore(value: 0)
        session.dataTask(with: req) { data, response, error in
            if let http = response as? HTTPURLResponse {
                result.status = http.statusCode
                result.finalURL = http.url?.absoluteString ?? url
            }
            if let data { result.data = data }
            sema.signal()
        }.resume()
        _ = sema.wait(timeout: .now() + req.timeoutInterval + 5)

        result.text = decode(data: result.data, forcedEncoding: options["encoding"] as? String)
        return result
    }

    /// 自动识别 GBK / UTF-8（对齐 ssts「自动识别编码」）
    private func decode(data: Data, forcedEncoding: String?) -> String {
        if let forced = forcedEncoding?.lowercased() {
            let enc = forced.contains("gb") ? String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
                        : forced.contains("utf") ? String.Encoding.utf8 : String.Encoding.utf8
            return String(data: data, encoding: enc) ?? String(decoding: data, as: UTF8.self)
        }
        if let s = String(data: data, encoding: .utf8) { return s }
        let gbk = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        return String(data: data, encoding: gbk) ?? String(decoding: data, as: UTF8.self)
    }

    // MARK: - 各 host 方法的 JS block

    private func makeGetString() -> @convention(block) (String, JSValue?) -> JSValue {
        { [weak self] url, opts in
            guard let self, let ctx = self.context else {
                return JSValue(nullIn: JSContext())
            }
            let r = self.request(url: url, options: self.parseOptions(opts))
            if r.status < 200 || r.status >= 300 {
                self.raiseJS("HTTP \(r.status)", status: r.status)
                return JSValue(nullIn: ctx)
            }
            return JSValue(object: r.text, in: ctx)
        }
    }

    private func makeGetHtml() -> @convention(block) (String, JSValue?) -> JSValue {
        { [weak self] url, opts in
            guard let self, let ctx = self.context else { return JSValue(newObjectIn: JSContext())! }
            let r = self.request(url: url, options: self.parseOptions(opts))
            let doc = try? SwiftSoup.parse(r.text, r.finalURL)
            return SSTSDOMElement(element: doc, document: doc, baseURL: r.finalURL, context: ctx).asJSValue()
        }
    }

    private func makeParseHtml() -> @convention(block) (String, String) -> JSValue {
        { [weak self] html, base in
            guard let self, let ctx = self.context else { return JSValue(newObjectIn: JSContext())! }
            let doc = try? SwiftSoup.parse(html, base)
            return SSTSDOMElement(element: doc, document: doc, baseURL: base, context: ctx).asJSValue()
        }
    }

    private func makeGetJson() -> @convention(block) (String, JSValue?) -> JSValue {
        { [weak self] url, opts in
            guard let self, let ctx = self.context else { return JSValue(newObjectIn: JSContext())! }
            let r = self.request(url: url, options: self.parseOptions(opts))
            var text = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
            // 兼容 JSONP：去掉 callback(...) 外壳
            if let first = text.first, first != "{" && first != "[" {
                if let open = text.firstIndex(of: "("), text.last == ")" {
                    text = String(text[text.index(after: open)..<text.index(before: text.endIndex)])
                }
            }
            // 绝不把网络文本拼进 evaluateScript（大 JSON/特殊字符会失败）。
            // 也从 JS 全局对象直接取 JSON.parse（属性访问），不在 JS 执行栈中重入 evaluateScript。
            guard let jsonObj = ctx.objectForKeyedSubscript("JSON"),
                  let parseFn = jsonObj.objectForKeyedSubscript("parse"),
                  let jsText = JSValue(object: text, in: ctx) else { return JSValue(newObjectIn: ctx)! }
            let parsed = parseFn.call(withArguments: [jsText])
            if parsed == nil || parsed!.isUndefined || parsed!.isNull {
                self.onLog?("[getJson] 解析失败 HTTP\(r.status) \(url) : \(String(text.prefix(120)))")
                return JSValue(newObjectIn: ctx)!
            }
            return parsed!
        }
    }

    private func makeFetch() -> @convention(block) (String, JSValue?) -> JSValue {
        { [weak self] url, opts in
            guard let self, let ctx = self.context else { return JSValue(newObjectIn: JSContext())! }
            let r = self.request(url: url, options: self.parseOptions(opts))
            let obj = JSValue(newObjectIn: ctx)!
            obj.setObject(r.status, forKeyedSubscript: "status" as NSString)
            obj.setObject(r.text, forKeyedSubscript: "body" as NSString)
            return obj
        }
    }

    private func makeStatus() -> @convention(block) (String, JSValue?) -> Int32 {
        { [weak self] url, opts in
            guard let self else { return 0 }
            var o = self.parseOptions(opts)
            o["method"] = "HEAD"
            return Int32(self.request(url: url, options: o).status)
        }
    }

    private func makeFinalUrl() -> @convention(block) (String, JSValue?) -> String {
        { [weak self] url, opts in
            guard let self else { return url }
            return self.request(url: url, options: self.parseOptions(opts)).finalURL
        }
    }

    private func makeCookies() -> @convention(block) (String) -> String {
        { [weak self] url in
            guard let self, let u = URL(string: url),
                  let cookies = self.cookieStore.cookies(for: u) else { return "" }
            return cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        }
    }

    private func makeGetPref() -> @convention(block) (String, JSValue?) -> JSValue {
        { [weak self] key, defaultValue in
            guard let self else { return JSValue(nullIn: JSContext()) }
            let fullKey = "\(self.moduleID).pref.\(key)"
            let v = self.preferences.string(forKey: fullKey)
            if let v { return JSValue(object: v, in: self.context ?? JSContext()) }
            return defaultValue ?? JSValue(nullIn: self.context ?? JSContext())
        }
    }

    private func makeSetPref() -> @convention(block) (String, String) -> Void {
        { [weak self] key, value in
            guard let self else { return }
            self.preferences.set(value, forKey: "\(self.moduleID).pref.\(key)")
        }
    }

    private func makeToast() -> @convention(block) (String) -> Void {
        { [weak self] msg in self?.onToast?(msg) }
    }

    private func makeLog() -> @convention(block) (String) -> Void {
        { [weak self] msg in
            guard let self else { return }
            self.onLog?(msg)
            self.logger.log(msg, level: .info, tag: "听书")
        }
    }

    private func makeProgress() -> @convention(block) (JSValue?) -> Void {
        { [weak self] value in
            guard let self else { return }
            let info: String? = (value?.isNull ?? true) ? nil : value?.toString()
            self.onProgress?(info)
        }
    }

    private func makeSleep() -> @convention(block) (Int32) -> Void {
        { ms in
            guard ms > 0 else { return }
            Thread.sleep(forTimeInterval: Double(ms) / 1000.0)
        }
    }

    private func makeReadCache() -> @convention(block) (String) -> String {
        { [weak self] name in
            guard let self else { return "" }
            let url = self.cacheDirectory.appendingPathComponent(self.safeName(name))
            return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        }
    }

    private func makeWriteCache() -> @convention(block) (String, String) -> Void {
        { [weak self] name, text in
            guard let self else { return }
            let url = self.cacheDirectory.appendingPathComponent(self.safeName(name))
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private func makeCacheAge() -> @convention(block) (String) -> Double {
        { [weak self] name in
            guard let self else { return -1 }
            let url = self.cacheDirectory.appendingPathComponent(self.safeName(name))
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let date = attrs[.modificationDate] as? Date else { return -1 }
            return Date().timeIntervalSince(date) * 1000
        }
    }

    private func makeUserAgent() -> @convention(block) (Bool) -> String {
        { [weak self] desktop in desktop ? (self?.desktopUA ?? "") : (self?.mobileUA ?? "") }
    }

    /// ShunSources: host.uuid() —— 生成一个随机 UUID（去横线小写）
    private func makeUUID() -> @convention(block) () -> String {
        { UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() }
    }

    /// ShunSources: host.webViewUA() —— 真实 WebView UA，用于过 Cloudflare 人机验证时保持一致
    private func makeWebViewUA() -> @convention(block) () -> String {
        { [weak self] in self?.mobileUA ?? "" }
    }

    /// ShunSources: host.htmlDecode() —— HTML 实体解码
    private func makeHtmlDecode() -> @convention(block) (String) -> String {
        { text in
            (try? SwiftSoup.parseBodyFragment(text).text()) ?? text
        }
    }

    /// ShunSources: host.md5() —— 接口签名用
    private func makeMD5() -> @convention(block) (String) -> String {
        { text in
            let data = Data(text.utf8)
            var digest = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
            data.withUnsafeBytes { _ = CC_MD5($0.baseAddress, CC_LONG(data.count), &digest) }
            return digest.map { String(format: "%02x", $0) }.joined()
        }
    }

    /// ShunSources: host.base64Decode() —— sites.js 里解混淆播放地址用
    private func makeBase64Decode() -> @convention(block) (String) -> String {
        { text in
            guard let data = Data(base64Encoded: text) else { return "" }
            return String(data: data, encoding: .utf8)
                ?? String(decoding: data, as: UTF8.self)
        }
    }

    private func makeBase64Encode() -> @convention(block) (String) -> String {
        { Data($0.utf8).base64EncodedString() }
    }

    // MARK: - 补齐：并发请求 / WebView 嗅探 / AES 解密

    /// getStrings(urls, options, concurrency)：并发请求多个地址，失败位置为 null
    private func makeGetStrings() -> @convention(block) (JSValue, JSValue?, JSValue?) -> JSValue {
        { [weak self] urlsValue, opts, concurrency in
            guard let self, let ctx = self.context else { return JSValue(newArrayIn: JSContext())! }
            let urls = urlsValue.toArray()?.compactMap { $0 as? String } ?? []
            let options = self.parseOptions(opts)
            let limit = Int(max(1, min(concurrency?.toInt32() ?? 5, 16)))
            let result = JSValue(newArrayIn: ctx)!
            let lock = NSLock()
            var texts = [String?](repeating: nil, count: urls.count)
            let group = DispatchGroup()
            let sema = DispatchSemaphore(value: limit)
            for (i, u) in urls.enumerated() {
                sema.wait()
                group.enter()
                DispatchQueue.global().async {
                    let r = self.request(url: u, options: options)
                    if r.status >= 200 && r.status < 300 {
                        lock.lock(); texts[i] = r.text; lock.unlock()
                    }
                    group.leave()
                    sema.signal()
                }
            }
            group.wait()
            for (i, text) in texts.enumerated() {
                if let text { result.setObject(text, atIndexedSubscript: i) }
                else { result.setObject(JSValue(nullIn: ctx)!, atIndexedSubscript: i) }
            }
            return result
        }
    }

    /// render(url, opts)：WebView 加载 → 反复执行 script → parse 判定，直到非空。
    /// opts: { desktop, script, parse, timeout(ms) }
    private func makeRender() -> @convention(block) (String, JSValue?) -> JSValue {
        { [weak self] url, opts in
            guard let self, let ctx = self.context else { return JSValue(nullIn: JSContext()) }
            let desktop = opts?.objectForKeyedSubscript("desktop")?.toBool() ?? false
            // 默认超时从 25s 降到 12s：站点音频脚本通常几秒内完成，25s 只会让失败时干等太久。
            let ms = opts?.objectForKeyedSubscript("timeout")?.toInt32() ?? 12000
            let script = opts?.objectForKeyedSubscript("script")?.toString()
            let parse = opts?.objectForKeyedSubscript("parse")
            WebViewSniffer.shared.onLogFast = { [weak self] line in self?.onLog?(line) }
            let out = WebViewSniffer.shared.render(url: url, desktop: desktop,
                                                   scriptJS: script, parse: parse,
                                                   timeout: Double(ms) / 1000.0)
            self.onLog?("[渲染] \(out.isEmpty ? "空" : String(out.prefix(90)))")
            return out.isEmpty ? JSValue(nullIn: ctx) : JSValue(object: out, in: ctx)
        }
    }

    /// sniff(url, opts)：WebView 嗅探网络请求，validate 判定音频地址。
    /// opts: { desktop, validate, script, timeout(ms) }
    private func makeSniff() -> @convention(block) (String, JSValue?) -> JSValue {
        { [weak self] url, opts in
            guard let self, let ctx = self.context else { return JSValue(nullIn: JSContext()) }
            let desktop = opts?.objectForKeyedSubscript("desktop")?.toBool() ?? false
            let ms = opts?.objectForKeyedSubscript("timeout")?.toInt32() ?? 25000
            let script = opts?.objectForKeyedSubscript("script")?.toString()
            let validate = opts?.objectForKeyedSubscript("validate")
            let out = WebViewSniffer.shared.sniff(url: url, desktop: desktop,
                                                  validate: validate, scriptJS: script,
                                                  timeout: Double(ms) / 1000.0)
            return out.isEmpty ? JSValue(nullIn: ctx) : JSValue(object: out, in: ctx)
        }
    }

    /// aesEcbDecrypt(data, keyHex)：base64 密文 + 十六进制密钥，PKCS7 填充，返回明文
    private func makeAesEcbDecrypt() -> @convention(block) (String, String) -> String {
        { dataB64, keyHex in
            guard let cipher = Data(base64Encoded: dataB64),
                  let key = SSTSHostBridge.hexToBytes(keyHex),
                  [16, 24, 32].contains(key.count) else { return "" }
            let alg = CCAlgorithm(kCCAlgorithmAES)
            let opts = CCOptions(kCCOptionECBMode | kCCOptionPKCS7Padding)
            var out = [UInt8](repeating: 0, count: cipher.count + kCCBlockSizeAES128)
            var outLen = 0
            let status = key.withUnsafeBytes { keyBuf in
                cipher.withUnsafeBytes { cipherBuf in
                    CCCrypt(CCOperation(kCCDecrypt), alg, opts,
                            keyBuf.baseAddress, key.count, nil,
                            cipherBuf.baseAddress, cipher.count,
                            &out, out.count, &outLen)
                }
            }
            guard status == kCCSuccess else { return "" }
            return String(bytes: out.prefix(outLen), encoding: .utf8) ?? ""
        }
    }

    private static func hexToBytes(_ hex: String) -> Data? {
        let s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.count % 2 == 0 else { return nil }
        var bytes = [UInt8]()
        var i = s.startIndex
        while i < s.endIndex {
            let next = s.index(i, offsetBy: 2)
            guard let b = UInt8(s[i..<next], radix: 16) else { return nil }
            bytes.append(b)
            i = next
        }
        return Data(bytes)
    }

    private func safeName(_ name: String) -> String {
        let allowed = name.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "." || $0 == "_" || $0 == "-" }
        return String(String.UnicodeScalarView(allowed)).isEmpty ? "cache" : String(String.UnicodeScalarView(allowed))
    }

    private func raiseJS(_ message: String, status: Int) {
        // 绝不设置 ctx.exception：40 个源共用一个 JSContext，一处异常残留会污染
        // 后续所有源的调用，导致「前几个有数据、后面全空」。改为只记录诊断日志。
        onLog?("[HTTP \(status)] \(message)")
    }
}
