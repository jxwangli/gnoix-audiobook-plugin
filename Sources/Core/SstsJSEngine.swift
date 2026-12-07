import Foundation
import JavaScriptCore
import ZIPFoundation
import SwiftSoup
import CommonCrypto
import GnoixPluginKit

/// JSValue 的类型别名——隔离 JavaScriptCore 的 Sendable 警告，
/// 并保证所有 JS 对象只在 jsQueue 上访问（同一 serial queue = 线程安全）。
public typealias JSValueRef = JSValue

/// 每个已导入的 ssts ZIP 插件对应一个 SstsJSEngine 实例。
/// 职责：
/// 1. 建 JSContext，注入 ssts 全局辅助函数（str/int/items/at/regexInt/parseJson/uuid/base64/md5/sha256/htmlDecode）
/// 2. 注入 this.host（SSTSHostBridge）
/// 3. 执行 manifest.scripts 里的 JS，捕获 registerSource({...})
/// 4. 同步调用源方法（search/categoryPage/bookDetail/audio 等）
public final class SstsJSEngine: @unchecked Sendable {

    private let context: JSContext
    private let bridge: SSTSHostBridge
    private let jsQueue = DispatchQueue(label: "audiobook.js.\(UUID().uuidString)", qos: .userInitiated)
    private(set) var sources: [SstsSource] = []

    /// 【v1.1.0】音频解析缓存：audio() 往往要同步请求章节页 + 嗅探音频地址，
    /// 重复点播/翻页返回时若每次都重解析会明显卡顿。按「源+分集地址」缓存结果，
    /// 只在解析出非空地址时缓存（失败不缓存，便于重试）。
    private let audioCacheLock = NSLock()
    private var audioCache: [String: SstsAudioInfo] = [:]

    public var onLog: ((String) -> Void)? { didSet { bridge.onLog = onLog } }
    public var onToast: ((String) -> Void)? { didSet { bridge.onToast = onToast } }
    public var onProgress: ((String?) -> Void)? { didSet { bridge.onProgress = onProgress } }

    init(moduleID: String, dataDirectory: URL, cacheDirectory: URL,
         preferences: GnoixPreferencesProviding, logger: GnoixLogging) {
        let ctx = JSContext()!
        self.context = ctx
        self.bridge = SSTSHostBridge(moduleID: moduleID, dataDirectory: dataDirectory,
                                     cacheDirectory: cacheDirectory, preferences: preferences,
                                     logger: logger, context: ctx, jsQueue: jsQueue)

        ctx.exceptionHandler = { [weak self] _, error in
            let msg = "JS 异常: \(error?.toString() ?? "未知")"
            logger.log(msg, level: .error, tag: "听书")
            self?.bridge.onLog?(msg)   // 同步到插件页调试日志，便于真机诊断
        }
        installGlobals()
        bridge.install(into: ctx)
        // 版本标识：让真机调试日志能明确显示当前加载的插件版本，避免误判装了旧包。
        let ver = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? (Bundle(for: SstsJSEngine.self).object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
            ?? "?"
        logger.log("听书引擎就绪 bundle版本=\(ver)", level: .info, tag: "听书")
    }

    // MARK: - 全局辅助函数（对齐 ssts 指南第 7 节）

    private func installGlobals() {
        let ctx = context

        // registerSource：捕获脚本注册的源对象
        let register: @convention(block) (JSValue) -> Void = { [weak self] obj in
            guard let self else { return }
            func safeStr(_ key: String, _ fallback: String = "") -> String {
                SstsJSEngine.safeStr(obj.objectForKeyedSubscript(key), fallback)
            }
            let id = safeStr("id")
            guard !id.isEmpty else {
                self.bridge.onLog?("registerSource 缺少 id，已忽略")
                return
            }
            let source = SstsSource(
                id: id,
                name: safeStr("name", id),
                url: safeStr("url"),
                description: safeStr("description"),
                group: safeStr("group", safeStr("site", "听书")),
                multipleEpisodePages: obj.objectForKeyedSubscript("multipleEpisodePages")?.toBool() ?? false,
                enabledByDefault: obj.objectForKeyedSubscript("enabledByDefault")?.toBool() ?? true,
                scriptObject: obj,
                engine: self
            )
            // 【v1.6.0】缓存是否定义了 loginUrl（用于搜索页"需验证"标记）
            if let login = obj.objectForKeyedSubscript("loginUrl") {
                source.hasLogin = !login.isUndefined && !login.isNull
            }
            // 把 host 注入源对象，使 this.host.* 在源方法里可用
            if let host = ctx.objectForKeyedSubscript("host") {
                obj.setObject(host, forKeyedSubscript: "host" as NSString)
            }
            self.sources.append(source)
        }
        ctx.setObject(register, forKeyedSubscript: "registerSource" as NSString)

        // str(json, 'data.list.0.name', 默认'') —— 点路径取值
        let strFn: @convention(block) (JSValue, String, JSValue?) -> String = { root, path, def in
            let v = SstsJSEngine.safeStr(SstsJSEngine.value(at: path, in: root))
            return v.isEmpty ? SstsJSEngine.safeStr(def) : v
        }
        ctx.setObject(strFn, forKeyedSubscript: "str" as NSString)

        let intFn: @convention(block) (JSValue, String, JSValue?) -> Int32 = { root, path, def in
            if let v = SstsJSEngine.value(at: path, in: root) { return v.toInt32() }
            return def?.toInt32() ?? 0
        }
        ctx.setObject(intFn, forKeyedSubscript: "int" as NSString)

        let itemsFn: @convention(block) (JSValue, String) -> JSValue = { root, path in
            guard let v = SstsJSEngine.value(at: path, in: root), v.isArray else { return JSValue(newArrayIn: ctx)! }
            return v
        }
        ctx.setObject(itemsFn, forKeyedSubscript: "items" as NSString)

        let atFn: @convention(block) (JSValue, String) -> JSValue = { root, path in
            SstsJSEngine.value(at: path, in: root) ?? JSValue(nullIn: ctx)
        }
        ctx.setObject(atFn, forKeyedSubscript: "at" as NSString)

        // regexInt(文本, /正则(\d+)/, 默认值)
        let regexIntFn: @convention(block) (String, JSValue, JSValue?) -> Int32 = { text, regex, def in
            guard let m = regex.call(withArguments: [text]), !m.isUndefined, !m.isNull else { return def?.toInt32() ?? 0 }
            if let captured = m.objectForKeyedSubscript("1"), !captured.isUndefined { return captured.toInt32() }
            return m.toInt32()
        }
        ctx.setObject(regexIntFn, forKeyedSubscript: "regexInt" as NSString)

        let parseJsonFn: @convention(block) (String) -> JSValue = { text in
            // 参数传递 + 属性访问，避免字符串拼接与 evaluateScript 重入
            guard let jsonObj = ctx.objectForKeyedSubscript("JSON"),
                  let parseFn = jsonObj.objectForKeyedSubscript("parse"),
                  let jsText = JSValue(object: text, in: ctx) else { return JSValue(nullIn: ctx) }
            return parseFn.call(withArguments: [jsText]) ?? JSValue(nullIn: ctx)
        }
        ctx.setObject(parseJsonFn, forKeyedSubscript: "parseJson" as NSString)

        let uuidFn: @convention(block) () -> String = { UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() }
        ctx.setObject(uuidFn, forKeyedSubscript: "uuid" as NSString)

        let b64enc: @convention(block) (String) -> String = { Data($0.utf8).base64EncodedString() }
        ctx.setObject(b64enc, forKeyedSubscript: "base64Encode" as NSString)
        let b64dec: @convention(block) (String) -> String = {
            String(data: Data(base64Encoded: $0) ?? Data(), encoding: .utf8) ?? ""
        }
        ctx.setObject(b64dec, forKeyedSubscript: "base64Decode" as NSString)

        let md5Fn: @convention(block) (String) -> String = { SstsJSEngine.md5($0) }
        ctx.setObject(md5Fn, forKeyedSubscript: "md5" as NSString)
        let shaFn: @convention(block) (String) -> String = { SstsJSEngine.sha256($0) }
        ctx.setObject(shaFn, forKeyedSubscript: "sha256" as NSString)

        let htmlDecodeFn: @convention(block) (String) -> String = {
            let decoded = try? SwiftSoup.parseBodyFragment($0).text()
            return decoded ?? $0
        }
        ctx.setObject(htmlDecodeFn, forKeyedSubscript: "htmlDecode" as NSString)
    }

    /// 点路径取值：'data.list.0.name'
    private static func value(at path: String, in root: JSValue) -> JSValue? {
        var cur: JSValue? = root
        for part in path.split(separator: ".") {
            guard let c = cur else { return nil }
            if let idx = Int(part) {
                cur = c.objectAtIndexedSubscript(idx)
            } else {
                cur = c.objectForKeyedSubscript(String(part))
            }
            if cur?.isUndefined ?? true { return nil }
        }
        return cur
    }

    /// 安全读取 JSValue 字符串：JavaScriptCore 里对 undefined/null 调用 toString()
    /// 会返回字面字符串 "undefined"/"null"，导致 `?? ""` 兜底失效，界面上显示
    /// "undefined"、封面 URL 变成非法的 "undefined"。必须显式判断后取空串。
    static func safeStr(_ v: JSValue?, _ fallback: String = "") -> String {
        guard let v, !v.isUndefined, !v.isNull else { return fallback }
        let s = v.toString() ?? fallback
        return (s == "undefined" || s == "null") ? fallback : s
    }

    static func jsStringLiteral(_ s: String) -> String {
        let escaped = s.replacingOccurrences(of: "\\", with: "\\\\")
                       .replacingOccurrences(of: "\"", with: "\\\"")
                       .replacingOccurrences(of: "\n", with: "\\n")
                       .replacingOccurrences(of: "\r", with: "\\r")
        return "\"\(escaped)\""
    }

    static func md5(_ s: String) -> String {
        let data = Data(s.utf8)
        var digest = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
        data.withUnsafeBytes { _ = CC_MD5($0.baseAddress, CC_LONG(data.count), &digest) }
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func sha256(_ s: String) -> String {
        let data = Data(s.utf8)
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        data.withUnsafeBytes { _ = CC_SHA256($0.baseAddress, CC_LONG(data.count), &digest) }
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - 执行脚本 & 加载源

    /// 加载并执行插件包里的脚本（按 manifest.scripts 顺序，共用全局作用域）
    func loadScripts(_ scripts: [(name: String, code: String)]) {
        jsQueue.sync {
            for script in scripts {
                context.evaluateScript(script.code)
            }
        }
    }

    // MARK: - 同步调用源方法（在 jsQueue 上执行，返回结果值）

    private func invoke(_ source: SstsSource, method: String, args: [Any]) -> JSValue? {
        var result: JSValue?
        jsQueue.sync {
            guard let fn = source.scriptObject.objectForKeyedSubscript(method), !fn.isUndefined else { return }
            let ctx = self.context
            // 关键：40 个源共用一个 JSContext。调用前清空残留异常，避免上一位源的
            // 异常污染本次调用（这是「前几个源有数据、后面全空」的根因之一）。
            ctx.exception = nil
            // 必须用 Function.prototype.apply 把 this 绑定到源对象本身。
            // 直接 fn.call(withArguments:) 时 this 是全局对象，书源里的
            // this.url / this.fromLrts / this.host 等会失效。
            let applyFn = ctx.evaluateScript("(function(f,s,a){return f.apply(s,a);})")
            let jsArgs = JSValue(newArrayIn: ctx)!
            for (i, arg) in args.enumerated() {
                jsArgs.setObject(arg, atIndexedSubscript: i)
            }
            result = applyFn?.call(withArguments: [fn, source.scriptObject, jsArgs])
            // 调用后如仍有异常，记录到调试日志并清空，防止污染下一个源。
            if let ex = ctx.exception {
                self.bridge.onLog?("[\(source.name).\(method)] \(ex.toString() ?? "异常")")
                ctx.exception = nil
            }
        }
        return result
    }

    func search(_ source: SstsSource, keywords: String, page: Int) -> SstsSearchResult {
        guard let v = invoke(source, method: "search", args: [keywords, page]) else {
            self.bridge.onLog?("[搜索] \(source.name): 无返回")
            return SstsSearchResult()
        }
        let books = parseBooks(v.objectForKeyedSubscript("books"))
        let total = Int(v.objectForKeyedSubscript("totalPage")?.toInt32() ?? Int32(page))
        self.bridge.onLog?("[搜索] \(source.name): \(books.count) 本")
        return SstsSearchResult(books: books, totalPage: total)
    }

    func categoryMenus(_ source: SstsSource) -> [SstsCategoryMenu] {
        guard let v = invoke(source, method: "categoryMenus", args: []) else {
            self.bridge.onLog?("[菜单] \(source.name): 无返回")
            return []
        }
        guard v.isArray, let count = v.toArray()?.count else {
            self.bridge.onLog?("[菜单] \(source.name): 返回值非数组")
            return []
        }
        var menus: [SstsCategoryMenu] = []
        for i in 0..<count {
            // 关键：toArray() 的元素仍是 JSValue，必须用 objectForKeyedSubscript 取字段。
            // 之前写成 `item as? [AnyHashable: Any]` 会把所有元素过滤掉，导致发现页一直空。
            guard let menu = v.objectAtIndexedSubscript(i), !menu.isNull, !menu.isUndefined else { continue }
            let title = SstsJSEngine.safeStr(menu.objectForKeyedSubscript("title"))
            var tabs: [SstsCategoryTab] = []
            if let tabsVal = menu.objectForKeyedSubscript("tabs"), tabsVal.isArray {
                let tabCount = tabsVal.toArray()?.count ?? 0
                for j in 0..<tabCount {
                    guard let t = tabsVal.objectAtIndexedSubscript(j) else { continue }
                    let tt = SstsJSEngine.safeStr(t.objectForKeyedSubscript("title"))
                    let u = SstsJSEngine.safeStr(t.objectForKeyedSubscript("url"))
                    guard !tt.isEmpty || !u.isEmpty else { continue }
                    tabs.append(SstsCategoryTab(title: tt, url: u))
                }
            }
            menus.append(SstsCategoryMenu(title: title, tabs: tabs))
        }
        self.bridge.onLog?("[菜单] \(source.name): \(menus.count) 组")
        return menus
    }
    
    func categoryPage(_ source: SstsSource, url: String) -> SstsCategoryResult {
        guard let v = invoke(source, method: "categoryPage", args: [url]) else { return SstsCategoryResult() }
        return SstsCategoryResult(
            books: parseBooks(v.objectForKeyedSubscript("books")),
            currentPage: Int(v.objectForKeyedSubscript("currentPage")?.toInt32() ?? 1),
            totalPage: Int(v.objectForKeyedSubscript("totalPage")?.toInt32() ?? 1),
            nextUrl: SstsJSEngine.safeStr(v.objectForKeyedSubscript("nextUrl"))
        )
    }

    func bookDetail(_ source: SstsSource, bookUrl: String, loadEpisodes: Bool, loadFullPages: Bool = false) -> SstsBookDetail {
        guard let v = invoke(source, method: "bookDetail", args: [bookUrl, loadEpisodes, loadFullPages]) else {
            return SstsBookDetail()
        }
        let episodes = parseEpisodes(v.objectForKeyedSubscript("episodes"))
        return SstsBookDetail(
            episodes: episodes,
            intro: SstsJSEngine.safeStr(v.objectForKeyedSubscript("intro")),
            author: SstsJSEngine.safeStr(v.objectForKeyedSubscript("author")),
            artist: SstsJSEngine.safeStr(v.objectForKeyedSubscript("artist")),
            coverUrl: SstsJSEngine.safeStr(v.objectForKeyedSubscript("coverUrl")),
            title: SstsJSEngine.safeStr(v.objectForKeyedSubscript("title")),
            status: SstsJSEngine.safeStr(v.objectForKeyedSubscript("status"))
        )
    }

    /// 音频解析结果：地址 + 请求头（ShunSources 的 audio() 可能返回 {url, headers} 对象）
    public struct SstsAudioInfo {
        public let url: String
        public let headers: [String: String]?
    }

    /// 调用源的 audio()：兼容「字符串地址」与「{url, headers} 对象」两种返回值。
    /// 这是 ShunSources 书源能否出声的关键——直接 toString() 对象会得到 "[object Object]"。
    func audioInfo(_ source: SstsSource, episodeUrl: String) -> SstsAudioInfo {
        let cacheKey = "\(source.id)||\(episodeUrl)"
        audioCacheLock.lock()
        if let cached = audioCache[cacheKey] {
            audioCacheLock.unlock()
            self.bridge.onLog?("[音频] \(source.name): 命中缓存 \(String(episodeUrl.prefix(60)))")
            return cached
        }
        audioCacheLock.unlock()
        let result = audioInfoUncached(source, episodeUrl: episodeUrl)
        // 只缓存非空地址；失败结果不缓存，便于下次重试
        if !result.url.isEmpty {
            audioCacheLock.lock()
            audioCache[cacheKey] = result
            audioCacheLock.unlock()
        }
        return result
    }

    /// 真实解析（未缓存）——原 audioInfo 实现，命中缓存时跳过。
    private func audioInfoUncached(_ source: SstsSource, episodeUrl: String) -> SstsAudioInfo {
        self.bridge.onLog?("[音频] \(source.name): 请求分集 \(String(episodeUrl.prefix(90)))")

        // ===== 优先：纯 HTTP 直取 guoguo 系 CMS 音频地址 =====
        // 这些站的 audio() 依赖 WebView 渲染拿 #jp_audio_0，而 WKWebView 在本环境常渲染失败（[渲染] 空）。
        // 实测音频地址来自分集页 meta + POST /?s=api-getneoplay，纯 HTTP 可秒级拿到，
        // 且完全绕开 JS/WebView 链路。仅当直取成功才返回，失败则继续走原 JS audio() 流程。
        if let direct = WebViewSniffer.httpAudioFast(url: episodeUrl, log: { [weak self] line in
            self?.bridge.onLog?(line)
        }) {
            self.bridge.onLog?("[音频] \(source.name): HTTP直取成功 \(String(direct.prefix(90)))")
            return SstsAudioInfo(url: direct, headers: audioHeaders(source, audioUrl: direct))
        }

        // 没写 audio() 表示章节地址本身就是音频
        guard let fn = source.scriptObject.objectForKeyedSubscript("audio"), !fn.isUndefined else {
            return SstsAudioInfo(url: episodeUrl, headers: audioHeaders(source, audioUrl: episodeUrl))
        }
        guard let v = invoke(source, method: "audio", args: [episodeUrl]) else {
            self.bridge.onLog?("[音频] \(source.name): audio() 无返回，回退章节地址")
            return SstsAudioInfo(url: episodeUrl, headers: nil)
        }
        if v.isString {
            let url = SstsJSEngine.safeStr(v)
            self.bridge.onLog?("[音频] \(source.name): \(url.isEmpty ? "空地址→回退章节页" : String(url.prefix(80)))")
            return SstsAudioInfo(url: url.isEmpty ? episodeUrl : url,
                                 headers: audioHeaders(source, audioUrl: url))
        }
        if v.isObject {
            let url = SstsJSEngine.safeStr(v.objectForKeyedSubscript("url"))
            self.bridge.onLog?("[音频] \(source.name)(对象): \(url.isEmpty ? "空地址" : String(url.prefix(80)))")
            var headersDict: [String: String]? = nil
            if let headersValue = v.objectForKeyedSubscript("headers") {
                headersDict = parseHeaders(headersValue)
            }
            if headersDict == nil {
                headersDict = audioHeaders(source, audioUrl: url)
            }
            return SstsAudioInfo(url: url.isEmpty ? episodeUrl : url, headers: headersDict)
        }
        // 非字符串非对象（null/undefined/bool）：audio() 解析失败，必须留日志便于定位。
        self.bridge.onLog?("[音频] \(source.name): audio() 返回异常类型(\(v.isNull ? "null" : "其他"))，回退章节页")
        return SstsAudioInfo(url: episodeUrl, headers: nil)
    }

    private func parseHeaders(_ value: JSValue) -> [String: String]? {
        guard !value.isNull, !value.isUndefined, value.isObject else { return nil }
        var result: [String: String] = [:]
        // 用 Object.keys 枚举，逐值 toString，避免 toDictionary() 元素类型不确定导致 header 丢失
        let ctx = self.context
        guard let keysFn = ctx.evaluateScript("(function(o){return Object.keys(o);})"),
              let keys = keysFn.call(withArguments: [value]) else { return nil }
        let count = keys.toArray()?.count ?? 0
        for i in 0..<count {
            guard let k = keys.objectAtIndexedSubscript(i)?.toString(),
                  let v = value.objectForKeyedSubscript(k) else { continue }
            result[k] = SstsJSEngine.safeStr(v)
        }
        return result.isEmpty ? nil : result
    }

    func audio(_ source: SstsSource, episodeUrl: String) -> String {
        audioInfo(source, episodeUrl: episodeUrl).url
    }

    func audioHeaders(_ source: SstsSource, audioUrl: String) -> [String: String]? {
        guard let v = invoke(source, method: "audioHeaders", args: [audioUrl]) else { return nil }
        return parseHeaders(v)
    }

    /// 【v1.6.0】源是否有登录/验证入口（源脚本定义 loginUrl 即需验证）
    func needsVerification(_ source: SstsSource) -> Bool {
        guard let v = source.scriptObject.objectForKeyedSubscript("loginUrl") else { return false }
        return !v.isUndefined && !v.isNull
    }

    /// 【v1.6.0】对齐 5.8.1 CoverScraper：向源脚本索取封面防盗链 header。
    /// 源脚本约定 coverHeaders(coverUrl) -> {Referer: "..."} 或 null。
    func coverHeaders(_ source: SstsSource, coverURL: String) -> [String: String]? {
        guard !coverURL.isEmpty else { return nil }
        guard let v = invoke(source, method: "coverHeaders", args: [coverURL]) else { return nil }
        return parseHeaders(v)
    }

    private func parseBooks(_ value: JSValue?) -> [SstsBook] {
        guard let value, value.isArray, let count = value.toArray()?.count else { return [] }
        var books: [SstsBook] = []
        for i in 0..<count {
            // toArray() 元素仍是 JSValue，必须逐字段用 objectForKeyedSubscript 取。
            guard let d = value.objectAtIndexedSubscript(i), !d.isNull, !d.isUndefined else { continue }
            let url = SstsJSEngine.safeStr(d.objectForKeyedSubscript("bookUrl"))
            guard !url.isEmpty && url != "undefined" else { continue }
            books.append(SstsBook(
                coverUrl: SstsJSEngine.safeStr(d.objectForKeyedSubscript("coverUrl")),
                bookUrl: url,
                title: SstsJSEngine.safeStr(d.objectForKeyedSubscript("title")),
                author: SstsJSEngine.safeStr(d.objectForKeyedSubscript("author")),
                artist: SstsJSEngine.safeStr(d.objectForKeyedSubscript("artist")),
                intro: SstsJSEngine.safeStr(d.objectForKeyedSubscript("intro")),
                status: SstsJSEngine.safeStr(d.objectForKeyedSubscript("status"))
            ))
        }
        return books
    }

    private func parseEpisodes(_ value: JSValue?) -> [SstsEpisode] {
        guard let value, value.isArray, let count = value.toArray()?.count else { return [] }
        var episodes: [SstsEpisode] = []
        for i in 0..<count {
            guard let d = value.objectAtIndexedSubscript(i), !d.isNull, !d.isUndefined else { continue }
            let url = SstsJSEngine.safeStr(d.objectForKeyedSubscript("url"))
            guard !url.isEmpty else { continue }
            var startTime: Int64 = 0
            if let st = d.objectForKeyedSubscript("startTime"), !st.isUndefined, !st.isNull {
                if st.isNumber { startTime = Int64(st.toInt32()) }
                else if let s = st.toString() { startTime = Int64(s) ?? 0 }
            }
            let isFreeVal = d.objectForKeyedSubscript("isFree")
            let liveVal = d.objectForKeyedSubscript("live")
            let isFree = isFreeVal?.isUndefined == false && isFreeVal?.isNull == false ? (isFreeVal?.toBool() ?? true) : true
            let live = liveVal?.isUndefined == false && liveVal?.isNull == false ? (liveVal?.toBool() ?? false) : false
            episodes.append(SstsEpisode(
                title: SstsJSEngine.safeStr(d.objectForKeyedSubscript("title")),
                url: url,
                isFree: isFree,
                live: live,
                broadcastDate: SstsJSEngine.safeStr(d.objectForKeyedSubscript("broadcastDate")),
                startTime: startTime
            ))
        }
        return episodes
    }
}
