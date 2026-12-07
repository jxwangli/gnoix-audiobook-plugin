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
    private let candidatesLock = NSLock()
    private var candidates: [String] = []
    // 复用 semaphore，调用前 drain 掉上次可能滞留的 signal
    private let navSema = DispatchSemaphore(value: 0)
    private let evalSema = DispatchSemaphore(value: 0)
    private var evalResult: Any?
    private let handlerName = "sstsSniffer"

    private override init() { super.init() }

    // MARK: - WebView 生命周期（必须在主线程创建）

    private func ensureWebView() -> WKWebView {
        if Thread.isMainThread { return createIfNeeded() }
        var result: WKWebView!
        DispatchQueue.main.sync { result = self.createIfNeeded() }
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
        // 关键修复：iOS 上 frame=.zero 且完全离屏的 WKWebView 会被系统节流——
        // JS 定时器/异步 XHR（站点用 n2.js 异步请求音频地址）被暂停，导致 render 永远拿不到
        // <audio id="jp_audio_0" src>，audio() 回退章节页 → 0:00。
        // 给一个真实尺寸、alpha 极低(仍渲染)、挂到 keyWindow 底层的 web，确保 JS 正常执行，
        // 同时用户看不到（alpha 0.01 + 置于最底 + 禁止交互）。
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 240), configuration: config)
        web.navigationDelegate = self
        web.alpha = 0.01
        web.isUserInteractionEnabled = false
        if let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap({ $0.windows })
            .first(where: { $0.isKeyWindow }) {
            web.frame = CGRect(x: 0, y: 0, width: 1, height: 1) // 挂窗后缩到极小，减少视觉影响
            window.insertSubview(web, at: 0)
        } else {
            web.isHidden = true // 兜底：拿不到 window 时隐藏
        }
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
        let web = ensureWebView()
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
        let web = ensureWebView()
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

    // MARK: - sniff：捕获页面网络请求，validate 判定哪个是音频

    /// - Parameters:
    ///   - validateJS: 判定候选地址的 JS 函数（JSValue）；nil 时按扩展名默认判定
    ///   - scriptJS: 可选的触发播放脚本
    public func sniff(url: String, desktop: Bool, validate: JSValue?, scriptJS: String?, timeout: TimeInterval) -> String {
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

    /// 默认音频判定：按扩展名 / m3u8 特征
    public static func looksLikeMedia(_ url: String) -> Bool {
        let lower = url.lowercased()
        let cleaned = lower.components(separatedBy: "?").first ?? lower
        return [".mp3", ".m4a", ".aac", ".wav", ".flac", ".m3u8", ".ogg", ".opus"].contains { cleaned.hasSuffix($0) }
    }
}
