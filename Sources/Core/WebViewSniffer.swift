import Foundation
import WebKit
import JavaScriptCore
import UIKit

/// WKWebView 驱动的 render / sniff。
///
/// 难点：ssts 的 host.render/sniff 是【同步阻塞】语义（JS 里 `var url = host.sniff(...)` 直接拿结果），
/// 而 WKWebView 的加载与脚本执行是【异步回调】。本类用 DispatchSemaphore 把异步流程转同步，
/// 运行于 SSTSHostBridge 的 jsQueue 后台线程，因此不会卡住 UI（主线程仍正常处理 WKWebView 回调）。
///
/// 约束：不要在「主线程正持有 jsQueue.sync」时调用本类（会造成 main.sync 死锁）。
/// ssts 的 render/sniff 只在源脚本的 audio() 内使用，且 audio() 经 UI 的 Task.detached 调用，
/// 主线程当时是空闲的，满足此约束。
public final class WebViewSniffer: NSObject, WKScriptMessageHandler, WKNavigationDelegate, @unchecked Sendable {

    public static let shared = WebViewSniffer()

    private var webView: WKWebView?
    // 【v1.1.6】串行锁：40 个源的搜索并发调用 render/sniff，必须互斥使用同一套
    // WKWebView + semaphore + candidates，否则互相 drain 信号、抢 load、并发 call JSValue 导致崩溃。
    private let renderLock = NSRecursiveLock()
    private let candidatesLock = NSLock()
    private var candidates: [String] = []
    // 复用 semaphore，调用前 drain 掉上次可能滞留的 signal
    private let navSema = DispatchSemaphore(value: 0)
    private let evalSema = DispatchSemaphore(value: 0)
    private var evalResult: Any?
    private let handlerName = "sstsSniffer"

    /// 纯 HTTP 快速通道的日志回调（由 HostBridge 绑定）
    public var onLogFast: ((String) -> Void)?

    private override init() { super.init() }

    // MARK: - WebView 生命周期（必须在主线程创建）

    /// 【v1.1.6】返回可选：主线程忙时超时返回 nil 而不是强制解包崩溃（signal 5 / SIGTRAP）。
    /// 调用方 load/evaluate 必须处理 nil，安全降级为空结果。
    private func ensureWebView() -> WKWebView? {
        if Thread.isMainThread { return createIfNeeded() }
        // 用 main.async + semaphore 等待，避免 main.sync 在「主线程持有 jsQueue.sync」时死锁。
        var result: WKWebView?
        let sema = DispatchSemaphore(value: 0)
        DispatchQueue.main.async {
            result = self.createIfNeeded()
            sema.signal()
        }
        if sema.wait(timeout: .now() + 5) == .timedOut {
            self.onLogFast?("[渲染] WebView创建超时(主线程忙)，安全跳过")
            return nil
        }
        return result
    }

    private func createIfNeeded() -> WKWebView {
        if let webView { return webView }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        // 关键：音量/自动播放策略放宽，保证音频脚本能正常注入 src。
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        let cc = WKUserContentController()
        cc.add(self, name: handlerName)

        // 在文档开始时注入请求 hook：捕获 XHR / fetch / <audio|video src> / window.open 等地址。
        let hook = """
        (function () {
          function post(u) {
            try { window.webkit.messageHandlers.\(handlerName).postMessage(String(u)); } catch (e) {}
          }
          var _open = XMLHttpRequest.prototype.open;
          XMLHttpRequest.prototype.open = function (m, u) { post(u); return _open.apply(this, arguments); };
          var _send = XMLHttpRequest.prototype.send;
          XMLHttpRequest.prototype.send = function (b) { if (this.responseURL) post(this.responseURL); return _send.apply(this, arguments); };
          if (window.fetch) {
            var _fetch = window.fetch;
            window.fetch = function (u, o) { post(u); return _fetch.apply(this, arguments); };
          }
          var _setAttr = Element.prototype.setAttribute;
          Element.prototype.setAttribute = function (n, v) {
            if ((n === 'src' || n === 'href') && /\\.(mp3|m4a|aac|wav|m3u8|flac)(\\?|$)/i.test(v || '')) post(v);
            return _setAttr.apply(this, arguments);
          };
          document.addEventListener('DOMContentLoaded', function () {
            var media = document.querySelectorAll('audio[src], video[src], source[src]');
            for (var i = 0; i < media.length; i++) post(media[i].getAttribute('src'));
          });
        })();
        """
        cc.addUserScript(WKUserScript(source: hook, injectionTime: .atDocumentStart, forMainFrameOnly: false))

        // 自动点播放按钮的脚本（在文档结束时注入，sniff 时还会再触发一次）
        let autoplay = """
        (function () {
          function clickAll() {
            var sels = ['video', 'audio', '.play', '#play', '.play-btn', '.player-play', '[class*=play]', '[id*=play]'];
            for (var i = 0; i < sels.length; i++) {
              var els = document.querySelectorAll(sels[i]);
              for (var j = 0; j < els.length; j++) { try { els[j].click(); } catch (e) {} }
            }
          }
          if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', clickAll);
          else clickAll();
        })();
        """
        cc.addUserScript(WKUserScript(source: autoplay, injectionTime: .atDocumentEnd, forMainFrameOnly: false))

        config.userContentController = cc
        // 离屏 WebView：仅作为少数仍需 JS 渲染的源的兜底。
        // guoguo 系（念音网等）已由 httpAudioFast 纯 HTTP 通道处理，不再依赖 WebView。
        // 注意：不挂到 window、不用 main.sync 之外的方式——ensureWebView 统一在 main 线程创建，
        // 避免与「主线程持有 jsQueue.sync」时产生死锁。
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = self
        web.isHidden = true
        webView = web
        return web
    }

    // MARK: - WKScriptMessageHandler

    public func userContentController(_ userContentController: WKUserContentController,
                                      didReceive message: WKScriptMessage) {
        guard message.name == handlerName, let url = message.body as? String, !url.isEmpty else { return }
        candidatesLock.lock()
        candidates.append(url)
        candidatesLock.unlock()
    }

    // MARK: - WKNavigationDelegate

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { navSema.signal() }
    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { navSema.signal() }
    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { navSema.signal() }

    // MARK: - 基础操作

    private func drain(_ sema: DispatchSemaphore) {
        while sema.wait(timeout: .now()) == .success {}
    }

    /// 同步加载页面（超时返回 false）
    private func load(_ url: String, desktop: Bool, timeout: TimeInterval) -> Bool {
        guard let web = ensureWebView() else { return false }
        // guoguo 系列站（念音网/有听网/乐听吧…）的播放页有一段跳转脚本：
        // 检测到手机 UA 就 window.location 跳到 m.ting15.com，那里没有桌面版 jPlayer，
        // 导致 audio() 的 parse 找不到 #jp_audio_0，播放地址为空→0:00。
        // 这些站的跳转条件是 `if (!urlhash.match("fromapp"))`，给 URL 追加 #fromapp 即可阻止跳转，
        // 让 WebView 停留在本页执行音频脚本。对其他源该片段无副作用。
        var effectiveURL = url
        if !effectiveURL.contains("#") {
            effectiveURL += "#fromapp"
        } else if !effectiveURL.contains("fromapp") {
            effectiveURL += "&fromapp"
        }
        guard let u = URL(string: effectiveURL) else { return false }
        // 桌面 UA：WKWebView 默认移动版 UA。多数站对桌面 UA 返回 403，此处统一用移动 UA 访问，
        // 配合 #fromapp 阻止跳转，反而能拿到完整播放页。真需要桌面版的极少源由 sniff 兜底。
        _ = desktop
        candidatesLock.lock(); candidates.removeAll(); candidatesLock.unlock()
        drain(navSema)
        var req = URLRequest(url: u)
        req.timeoutInterval = timeout
        DispatchQueue.main.async { web.load(req) }
        return navSema.wait(timeout: .now() + timeout) == .success
    }

    /// 同步执行 JS 并返回结果
    private func evaluate(_ js: String, timeout: TimeInterval) -> Any? {
        guard let web = ensureWebView() else { return nil }
        drain(evalSema)
        evalResult = nil
        DispatchQueue.main.async {
            web.evaluateJavaScript(js) { [weak self] result, _ in
                self?.evalResult = result
                self?.evalSema.signal()
            }
        }
        _ = evalSema.wait(timeout: .now() + timeout)
        return evalResult
    }

    // MARK: - render：反复执行 script，直到 parse 返回非空

    /// - Parameters:
    ///   - scriptJS: 每次执行的 JS（默认返回整页 HTML）
    ///   - parseJS: 处理 script 结果的 JS 函数（JSValue），返回 null 表示继续等待
    public func render(url: String, desktop: Bool, scriptJS: String?, parse: JSValue?, timeout: TimeInterval) -> String {
        // 【v1.1.6】串行化：并发搜索时多源同时 render，WebView/信号量不可重入。
        renderLock.lock()
        defer { renderLock.unlock() }
        return renderLocked(url: url, desktop: desktop, scriptJS: scriptJS, parse: parse, timeout: timeout)
    }

    private func renderLocked(url: String, desktop: Bool, scriptJS: String?, parse: JSValue?, timeout: TimeInterval) -> String {
        // ===== 纯 HTTP 快速通道（针对 guoguo 系 CMS：念音网/有听网/乐听吧/米听书/囧贼…）=====
        // 这些站的 audio() 用 host.render + parse 找 #jp_audio_0，但站点靠 JS 异步请求拿音频地址，
        // WKWebView 在这种宿主环境里经常渲染不出（[渲染] 空），导致 0:00。
        // 实测：音频地址来自分集页静态 HTML 的 <meta> + POST /?s=api-getneoplay，
        // 纯 HTTP 即可复现，无需 WebView，也不阻塞主线程。成功即返回，失败再走原 WebView 流程。
        if let fast = Self.httpAudioFast(url: url, log: { [weak self] line in self?.onLogFast?(line) }) {
            onLogFast?("[渲染HTTP] \(String(fast.prefix(100)))")
            return fast
        }
        guard load(url, desktop: desktop, timeout: timeout) else { return "" }
        let script = scriptJS ?? "document.documentElement.outerHTML"
        let deadline = Date().addingTimeInterval(timeout)
        var lastHTML = ""
        while Date() < deadline {
            if let value = evaluate(script, timeout: min(3, timeout)) {
                let text = (value as? String) ?? ""
                lastHTML = text
                if let parse, !parse.isUndefined && !parse.isNull {
                    if let out = parse.call(withArguments: [text]), !out.isUndefined && !out.isNull {
                        if let s = out.toString(), !s.isEmpty && s != "undefined" && s != "null" { return s }
                    }
                } else if !text.isEmpty {
                    return text
                }
            }
            // 兜底1：parse 回调失效（JSContext 状态异常等）时，直接从 HTML 里提取音频地址。
            // guoguo 系列站渲染后是 <audio id="jp_audio_0" src="...m4a">，正则稳定命中。
            if let audio = Self.extractAudioSrc(lastHTML), !audio.isEmpty { return audio }
            // 兜底2：从 WebView 捕获的网络请求里找音频地址（hook 记录所有 XHR/fetch/媒体 src）。
            candidatesLock.lock(); let snapshot = candidates; candidatesLock.unlock()
            if let media = snapshot.first(where: { Self.looksLikeMedia($0) }) { return media }
            Thread.sleep(forTimeInterval: 0.25)
        }
        // 超时后最后再试一次
        if let audio = Self.extractAudioSrc(lastHTML), !audio.isEmpty { return audio }
        candidatesLock.lock(); let final = candidates; candidatesLock.unlock()
        return final.first(where: { Self.looksLikeMedia($0) }) ?? ""
    }

    /// 从 HTML 里提取 audio/video/source 的 src，或 jPlayer 的 mp3/m4a 地址。
    /// 用 NSRegularExpression 避免引入额外依赖；优先 #jp_audio_0。
    private static func extractAudioSrc(_ html: String) -> String? {
        guard !html.isEmpty else { return nil }
        let patterns = [
            "<audio[^>]*id=[\"']jp_audio_0[\"'][^>]*src=[\"']([^\"']+)[\"']",
            "<audio[^>]*src=[\"']([^\"']+)[\"'][^>]*id=[\"']jp_audio_0[\"']",
            "<(?:audio|source)[^>]*src=[\"']([^\"']+\\.(?:m4a|mp3|aac|wav|flac|m3u8)[^\"']*)[\"']"
        ]
        for p in patterns {
            guard let re = try? NSRegularExpression(pattern: p, options: [.caseInsensitive]) else { continue }
            let range = NSRange(html.startIndex..., in: html)
            if let m = re.firstMatch(in: html, options: [], range: range), m.numberOfRanges > 1,
               let r = Range(m.range(at: 1), in: html) {
                let src = String(html[r])
                if src.hasPrefix("http") { return src }
            }
        }
        return nil
    }

    // MARK: - 纯 HTTP 音频快速通道（不依赖 WebView）

    /// guoguo 系 CMS 分集页：静态 HTML 里有 <meta name="_b"/"_cp"/"_p"/>，
    /// POST /?s=api-getneoplay 返回 {url, ourl, status}。全程 HTTP，秒级返回。
    private static let mobileUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
    // 【v1.1.0】官方 cms.js 的 guoguoSource.get() 用 desktop=true；分集页 JS 检测到移动 UA
    // 会 window.location 跳到 m.ting15.com。用桌面 UA 与该跳转逻辑对齐，避免走偏。
    private static let desktopUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"

    static func httpSync(_ req: URLRequest, timeout: TimeInterval = 10) -> (Int, Data) {
        let sema = DispatchSemaphore(value: 0)
        var status = 0
        var data = Data()
        URLSession.shared.dataTask(with: req) { d, resp, _ in
            if let h = resp as? HTTPURLResponse { status = h.statusCode }
            if let d { data = d }
            sema.signal()
        }.resume()
        _ = sema.wait(timeout: .now() + timeout + 3)
        return (status, data)
    }

    static func decodeText(_ data: Data) -> String {
        if let s = String(data: data, encoding: .utf8) { return s }
        let gbk = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        return String(data: data, encoding: gbk) ?? String(decoding: data, as: UTF8.self)
    }

    /// 【v1.1.0】把 JSON 字符串里的 \uXXXX（含中文）解码为真实字符。
    /// 实测念音网音频地址是 `...15-\u65e0\u654c.../0001.m4a`，字面量形式返回 404，
    /// 解码成中文后返回 206 audio/x-m4a。必须解码才能播放。
    static func decodeUnicodeEscapes(_ s: String) -> String {
        guard s.contains("\\u") else { return s }
        guard let re = try? NSRegularExpression(pattern: "\\\\u([0-9a-fA-F]{4})") else { return s }
        let ns = s as NSString
        let range = NSRange(location: 0, length: ns.length)
        var out = ""
        var last = 0
        for m in re.matches(in: s, options: [], range: range) {
            if m.range.location > last {
                out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            }
            if m.numberOfRanges > 1,
               let hexRange = Range(m.range(at: 1), in: s),
               let scalarValue = UInt32(s[hexRange], radix: 16),
               let scalar = Unicode.Scalar(scalarValue) {
                out.unicodeScalars.append(scalar)
            }
            last = m.range.location + m.range.length
        }
        if last < ns.length { out += ns.substring(from: last) }
        return out
    }

    static func metaValue(_ html: String, name: String) -> String? {
        let pats = [
            "<meta[^>]*name=[\"']\(name)[\"'][^>]*content=[\"']([^\"']*)[\"']",
            "<meta[^>]*content=[\"']([^\"']*)[\"'][^>]*name=[\"']\(name)[\"']"
        ]
        for p in pats {
            guard let re = try? NSRegularExpression(pattern: p, options: [.caseInsensitive]),
                  let m = re.firstMatch(in: html, options: [], range: NSRange(html.startIndex..., in: html)),
                  m.numberOfRanges > 1,
                  let r = Range(m.range(at: 1), in: html) else { continue }
            return String(html[r])
        }
        return nil
    }

    // 【v1.2.1 决定性修复】single-flight：同一集并发调用必须「等待并共享结果」，绝不能返回 nil。
    // v1.2.0 的回归：撞上并发的调用拿到 nil → audioInfo 回退 render → [渲染] 空 →
    // 把章节 HTML 页当音频交给播放器 → 播放页没反应。成功那次只是后台预取，没触发播放。
    // 这里用 NSCondition 实现：首个请求执行，其余并发请求阻塞等待，唤醒后读取同一份缓存结果。
    private static let audioCond = NSCondition()
    private static var audioCache: [String: (url: String, time: Date)] = [:]
    private static var audioFailed: [String: Date] = [:]   // 失败也短暂缓存，防惊群重试
    private static let cacheTTL: TimeInterval = 300
    private static let failTTL: TimeInterval = 15
    private static let waitTimeout: TimeInterval = 20

    public static func httpAudioFast(url: String, log: ((String) -> Void)? = nil) -> String? {
        let deadline = Date().addingTimeInterval(waitTimeout)
        audioCond.lock()
        while true {
            // 1. 命中成功缓存 → 共享结果
            if let hit = audioCache[url], Date().timeIntervalSince(hit.time) < cacheTTL {
                audioCond.unlock()
                log?("[直取] 命中缓存 \(String(hit.url.prefix(80)))")
                return hit.url
            }
            // 2. 同一 URL 正在请求中 → 阻塞等待，唤醒后回到循环顶部重新取缓存
            if inflight.contains(url) {
                let remain = deadline.timeIntervalSinceNow
                if remain <= 0 {
                    audioCond.unlock()
                    log?("[直取] 等待超时")
                    return nil
                }
                log?("[直取] 同集请求进行中，等待结果")
                audioCond.wait(until: deadline)
                continue
            }
            // 3. 最近失败过 → 短时不再重试，避免并发惊群
            if let failAt = audioFailed[url], Date().timeIntervalSince(failAt) < failTTL {
                audioCond.unlock()
                return nil
            }
            // 4. 由本次调用发起请求
            inflight.insert(url)
            audioCond.unlock()
            break
        }

        let result = httpAudioFastUncached(url: url, log: log)

        audioCond.lock()
        inflight.remove(url)
        if let result {
            audioCache[url] = (result, Date())
            audioFailed[url] = nil
        } else {
            audioFailed[url] = Date()
        }
        if audioCache.count > 40 {
            let sorted = audioCache.sorted { $0.value.time < $1.value.time }
            for item in sorted.prefix(sorted.count - 40) { audioCache.removeValue(forKey: item.key) }
        }
        audioCond.broadcast()   // 唤醒所有等待者重新取缓存
        audioCond.unlock()
        return result
    }
    private static var inflight: Set<String> = []

    private static func httpAudioFastUncached(url: String, log: ((String) -> Void)? = nil) -> String? {
        func L(_ s: String) { log?("[直取] \(s)") }
        guard let u = URL(string: url), let scheme = u.scheme?.lowercased(), scheme.hasPrefix("http"),
              let host = u.host else { L("URL解析失败 \(url)"); return nil }
        // 【v1.1.0 性能】直取通道仅对已知 guoguo 系站点有效（v5.7 包里是念音网/有听网）。
        // 旧版对所有源每集都先 GET 一次探测，其他 30+ 源白白多一次网络往返，拖慢进入播放。
        // 命中白名单才探测；其余直接返回 nil，走源自己的 audio() 流程（零额外开销）。
        let lcHost = host.lowercased()
        let guoguoHosts = ["nianyin.com", "ting15.com", "guoguo.org.cn", "ting55"]
        guard guoguoHosts.contains(where: { lcHost.contains($0) }) else {
            return nil
        }
        L("GET分集页 \(host)\(u.path)")
        // 1. GET 分集页，取 meta（桌面 UA：对齐官方 desktop=true，避开移动跳转）
        var pageReq = URLRequest(url: u)
        pageReq.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
        pageReq.setValue("\(scheme)://\(host)/", forHTTPHeaderField: "Referer")
        pageReq.timeoutInterval = 10
        let (pageStatus, pageData) = httpSync(pageReq)
        guard pageStatus >= 200 && pageStatus < 300 else { L("分集页HTTP \(pageStatus)"); return nil }
        let html = decodeText(pageData)
        L("分集页HTML \(html.count)字")
        guard let bookId = metaValue(html, name: "_b"),
              let page = metaValue(html, name: "_cp") else {
            L("无meta _b/_cp (前120字:\(String(html.prefix(120)).replacingOccurrences(of: "\n", with: " ")))")
            return nil
        }
        let isPay = metaValue(html, name: "_p") ?? "0"
        L("meta bookId=\(bookId) page=\(page) isPay=\(isPay)")
        // 确认是 guoguo 系 CMS：必须有 _b/_cp meta，且页面/脚本提到 getneoplay/guoguo/ting55/lianting
        guard html.contains("getneoplay") || html.contains("guoguo") || html.contains("ting55") || html.contains("lianting") else {
            L("非guoguo系CMS，跳过"); return nil
        }

        // 2. POST API（对齐官方 n2.js：bookId/isPay/page + xt/l header）
        guard let apiURL = URL(string: "\(scheme)://\(host)/?s=api-getneoplay") else { L("API URL失败"); return nil }
        var apiReq = URLRequest(url: apiURL)
        apiReq.httpMethod = "POST"
        apiReq.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
        apiReq.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        apiReq.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        apiReq.setValue(url, forHTTPHeaderField: "Referer")
        // 官方 n2.js 读取 meta _c → xt、_l → l 作为请求头（部分站点校验）
        if let xt = metaValue(html, name: "_c"), !xt.isEmpty { apiReq.setValue(xt, forHTTPHeaderField: "xt") }
        if let lv = metaValue(html, name: "_l"), !lv.isEmpty { apiReq.setValue(lv, forHTTPHeaderField: "l") }
        apiReq.httpBody = "bookId=\(bookId)&isPay=\(isPay)&page=\(page)".data(using: .utf8)
        apiReq.timeoutInterval = 10
        let (apiStatus, apiData) = httpSync(apiReq)
        guard apiStatus >= 200 && apiStatus < 300 else { L("API HTTP \(apiStatus)"); return nil }
        let jsonText = decodeText(apiData).trimmingCharacters(in: .whitespacesAndNewlines)
        L("API返回 \(String(jsonText.prefix(120)))")

        // 3. 解析 JSON 的 url / ourl
        //    【v1.1.0 决定性修复】官方 n2.js 的逻辑是：ourl 非空用 ourl，ourl 为空才用 url。
        //    实测念音网返回 {"url":"...0001.m4a","ourl":""} —— ourl 是空字符串。
        //    旧代码 `jsonString("ourl") ?? jsonString("url")` 在 ourl 为 ""（非 nil）时不会回退，
        //    导致 audio="" → 播放 0:00 / audio() 回退章节页卡死。必须显式判断空串。
        func jsonString(_ key: String) -> String? {
            guard let re = try? NSRegularExpression(pattern: "\"\(key)\"\\s*:\\s*\"((?:[^\"\\\\]|\\\\.)*)\""),
                  let m = re.firstMatch(in: jsonText, options: [], range: NSRange(jsonText.startIndex..., in: jsonText)),
                  m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: jsonText) else { return nil }
            return decodeUnicodeEscapes(
                String(jsonText[r]).replacingOccurrences(of: "\\/", with: "/")
            )
        }
        let ourl = jsonString("ourl") ?? ""
        let urlField = jsonString("url") ?? ""
        let audio = !ourl.hasPrefix("http") ? urlField : ourl
        guard audio.hasPrefix("http") else {
            L("JSON无音频地址 ourl=\(ourl.prefix(30)) url=\(urlField.prefix(30))")
            return nil
        }
        L("成功 \(String(audio.prefix(100)))")
        return audio
    }

    // MARK: - sniff：捕获页面网络请求，validate 判定哪个是音频

    /// - Parameters:
    ///   - validateJS: 判定候选地址的 JS 函数（JSValue）；nil 时按扩展名默认判定
    ///   - scriptJS: 可选的触发播放脚本
    public func sniff(url: String, desktop: Bool, validate: JSValue?, scriptJS: String?, timeout: TimeInterval) -> String {
        // 【v1.1.6】与 render 共用串行锁，避免并发踩踏 WebView。
        renderLock.lock()
        defer { renderLock.unlock() }
        return sniffLocked(url: url, desktop: desktop, validate: validate, scriptJS: scriptJS, timeout: timeout)
    }

    private func sniffLocked(url: String, desktop: Bool, validate: JSValue?, scriptJS: String?, timeout: TimeInterval) -> String {
        guard load(url, desktop: desktop, timeout: timeout) else { return "" }
        if let scriptJS, !scriptJS.isEmpty {
            _ = evaluate(scriptJS, timeout: min(3, timeout))
        } else {
            // 再点一次播放（有些站点是异步渲染的）
            _ = evaluate("(function(){var e=document.querySelectorAll('audio,video,[class*=play],[id*=play]');for(var i=0;i<e.length;i++){try{e[i].click()}catch(x){}}return true})()", timeout: min(3, timeout))
        }

        let deadline = Date().addingTimeInterval(min(timeout, 10))
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.2)
            let snapshot: [String]
            candidatesLock.lock(); snapshot = candidates; candidatesLock.unlock()
            for candidate in snapshot {
                if let validate, !validate.isUndefined && !validate.isNull {
                    if let ok = validate.call(withArguments: [candidate]), !ok.isUndefined && !ok.isNull, ok.toBool() {
                        return candidate
                    }
                } else if Self.looksLikeMedia(candidate) {
                    return candidate
                }
            }
        }
        return ""
    }

    /// 默认音频判定：对齐官方 Shun.containsAudioExt —— 地址中「包含」扩展名即算音频
    /// （官方注释：地址中包含常见音频扩展名）。旧版 hasSuffix 对 /audio/123.mp3/stream 这类会漏判。
    public static func looksLikeMedia(_ url: String) -> Bool {
        let lower = url.lowercased()
        guard lower.hasPrefix("http") else { return false }
        let exts = [".mp3", ".m4a", ".aac", ".wav", ".wma", ".flac", ".m3u8", ".ogg", ".opus", ".m4b", ".ape"]
        return exts.contains { lower.contains($0) }
    }
}
