import Foundation
import Combine
import SwiftUI
import GnoixPluginKit

/// 已安装插件的元数据（持久化到宿主注入的 dataDirectory）
public struct InstalledPlugin: Codable, Identifiable, Hashable {
    public var id: String { fileName }
    public let fileName: String
    public let name: String
    public let version: String
    public let author: String
    public let pluginDescription: String
    public var installedAt: Date

    public init(fileName: String, name: String, version: String, author: String,
                pluginDescription: String, installedAt: Date = Date()) {
        self.fileName = fileName
        self.name = name
        self.version = version
        self.author = author
        self.pluginDescription = pluginDescription
        self.installedAt = installedAt
    }
}

/// 源注册表：管理插件安装/删除/启用，持有各插件的 JS 引擎，提供聚合搜索。
@MainActor
public final class SourceRegistry: ObservableObject {

    @Published public private(set) var installed: [InstalledPlugin] = []
    @Published public private(set) var engines: [SstsJSEngine] = []
    @Published public var disabledSourceIDs: Set<String> = []

    // 【v1.1.7】源失败统计：记录每个源连续失败次数/最近失败时间，按阈值自动禁用异常源。
    // 借鉴小说插件的 SourceDiagnosticRecord + 健康检测，避免坏源反复拖慢搜索/发现/播放。
    public struct SourceFailureRecord: Codable {
        public var failures: Int = 0
        public var lastFailure: Date? = nil
        public var totalFailures: Int = 0
        public init() {}
    }
    @Published public private(set) var failureRecords: [String: SourceFailureRecord] = [:]
    private var failureFileURL: URL?
    /// 连续失败达到该阈值自动禁用（成功一次即清零）
    public var autoDisableThreshold: Int {
        get {
            let v = UserDefaults.standard.integer(forKey: "audiobook.failureThreshold")
            return v > 0 ? v : 5
        }
        set { UserDefaults.standard.set(newValue, forKey: "audiobook.failureThreshold") }
    }
    private var autoDisableEnabled: Bool {
        UserDefaults.standard.object(forKey: "audiobook.autoDisable") as? Bool ?? true
    }
    /// 全局调试日志：引擎创建时就绑定，任何页面产生日志都会收集到这里（插件页可查看）。
    /// 之前日志只挂在插件页 onAppear 才装的本地 hook 上，发现页点源时的日志全部丢失。
    @Published public private(set) var logs: [String] = []

    /// 搜索专用引擎池：每个源一个独立引擎（独立 JSContext + 独立 jsQueue）。
    /// 根因修复：原来 40 个源共用一个引擎的 jsQueue，所有源的网络请求在这个串行队列上排队，
    /// 每个源 desktop 403→mobile 回退要两次请求，全部搜完要十几分钟，导致界面一直"正在搜索"，
    /// 且播放的 audio() 也排在这个队尾，拿不到地址→0:00。独立引擎让各源真正并发。
    private var searchEngines: [String: SstsJSEngine] = [:]
    /// 每个源所属插件的脚本（懒创建搜索引擎时用）
    private var scriptsBySourceID: [String: [(String, String)]] = [:]

    public func appendLog(_ line: String) {
        logs.append(line)
        if logs.count > 300 { logs.removeFirst() }
    }

    public func clearLogs() { logs.removeAll() }

    // MARK: - 【v1.1.7】源失败统计与自动禁用

    private func loadFailureRecords() {
        guard let failureFileURL, let data = try? Data(contentsOf: failureFileURL),
              let map = try? JSONDecoder().decode([String: SourceFailureRecord].self, from: data) else { return }
        self.failureRecords = map
    }
    private func saveFailureRecords() {
        guard let failureFileURL, let data = try? JSONEncoder().encode(failureRecords) else { return }
        try? data.write(to: failureFileURL, options: .atomic)
    }

    /// 记录某源失败一次；连续失败达阈值则自动禁用（可关闭）。
    public func recordFailure(sourceID: String, reason: String = "") {
        var r = failureRecords[sourceID] ?? SourceFailureRecord()
        r.failures += 1
        r.totalFailures += 1
        r.lastFailure = Date()
        failureRecords[sourceID] = r
        if !reason.isEmpty { appendLog("[失败] \(sourceName(sourceID)): \(reason)（连续\(r.failures)次）") }
        if autoDisableEnabled && r.failures >= autoDisableThreshold && !disabledSourceIDs.contains(sourceID) {
            setSource(sourceID, enabled: false)
            appendLog("[自动禁用] \(sourceName(sourceID)) 连续失败\(r.failures)次，已停用")
        }
        saveFailureRecords()
    }

    /// 记录某源成功：连续失败计数清零。
    public func recordSuccess(sourceID: String) {
        guard var r = failureRecords[sourceID], r.failures > 0 else { return }
        r.failures = 0
        failureRecords[sourceID] = r
        saveFailureRecords()
    }

    public func failureCount(sourceID: String) -> Int { failureRecords[sourceID]?.failures ?? 0 }

    public func clearFailureRecords() {
        failureRecords.removeAll()
        saveFailureRecords()
    }

    private func sourceName(_ id: String) -> String { source(byID: id)?.name ?? id }

    /// 全部可用源（跨引擎）
    public var allSources: [SstsSource] { engines.flatMap { $0.sources } }

    /// 参与聚合搜索的源（有 search 方法且未禁用）
    public var searchableSources: [SstsSource] {
        allSources.filter { !disabledSourceIDs.contains($0.id) }
    }

    public static let shared = SourceRegistry()

    private var dataDirectory: URL?
    private var pluginsDirectory: URL?
    private var cacheDirectory: URL?
    private var preferences: GnoixPreferencesProviding?
    private var logger: GnoixLogging?
    private var metadataURL: URL?
    private var configured = false

    private init() {}

    /// 延迟配置：模块拿到宿主 context 后调用。重复调用无副作用。
    public func configureIfNeeded(dataDirectory: URL, cacheDirectory: URL,
                                  preferences: GnoixPreferencesProviding, logger: GnoixLogging) {
        guard !configured else { return }
        self.dataDirectory = dataDirectory
        self.pluginsDirectory = dataDirectory.appendingPathComponent("Plugins", isDirectory: true)
        self.cacheDirectory = cacheDirectory
        self.preferences = preferences
        self.logger = logger
        self.metadataURL = dataDirectory.appendingPathComponent("installed_plugins.json")
        self.failureFileURL = dataDirectory.appendingPathComponent("source_failures.json")
        loadFailureRecords()
        try? FileManager.default.createDirectory(at: self.pluginsDirectory!, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: self.cacheDirectory!, withIntermediateDirectories: true)
        loadMetadata()
        rebuildEngines()
        let disabled = preferences.string(forKey: "audiobook.disabledSources") ?? ""
        self.disabledSourceIDs = Set(disabled.split(separator: ",").map(String.init))
        configured = true
    }

    // MARK: - 持久化

    private func loadMetadata() {
        guard let metadataURL, let data = try? Data(contentsOf: metadataURL),
              let list = try? JSONDecoder().decode([InstalledPlugin].self, from: data) else { return }
        self.installed = list
    }

    private func saveMetadata() {
        guard let metadataURL, let data = try? JSONEncoder().encode(installed) else { return }
        try? data.write(to: metadataURL, options: .atomic)
    }

    private func rebuildEngines() {
        guard let dataDirectory, let cacheDirectory, let pluginsDirectory,
              let preferences, let logger else { return }
        var newEngines: [SstsJSEngine] = []
        // 插件变化后，旧的搜索引擎里注册的是旧源，必须整体丢弃重建。
        searchEngines.removeAll()
        scriptsBySourceID.removeAll()
        for plugin in installed {
            let zipURL = pluginsDirectory.appendingPathComponent(plugin.fileName)
            guard let pkg = try? SstsPluginLoader.load(from: zipURL, logger: logger) else { continue }
            let engine = SstsJSEngine(moduleID: "audiobook", dataDirectory: dataDirectory,
                                      cacheDirectory: cacheDirectory,
                                      preferences: preferences, logger: logger)
            // 关键：在引擎创建时立即绑定日志，保证发现页/搜索页产生的日志也能被收集。
            engine.onLog = { [weak self] line in
                Task { @MainActor in self?.appendLog(line) }
            }
            engine.loadScripts(pkg.scripts)
            engine.onLog?("[版本] 插件包 v\(plugin.version) · 兼容层 1.1.39 · 修复设置页最下面几个分组点不开(14组不再共享@State Set绑定,改为各自@State isExpanded+VStack+整行可点SettingNavRow); 1.1.38: 设置页按5.8.1重做(可折叠分组卡片:听书统计/外观/播放/搜索/内置源/电子书朗读/网盘/云同步/MCP插件开发,默认折叠,点按展开,附加账号/书签下载/书源健康/数据/关于分组保功能不丢); 1.1.37: 体积优化:剔除swiftmodule/Headers/dSYM编译元数据+对二进制strip -x去掉约6MB本地调试符号(入口走ObjC runtime注册不受影响,对齐官方插件),包体积3.9MB→约1.6MB; 1.1.36: 更新机制对齐官方商店插件:updateURL改为聚合index.json(dist分支raw直链无跳转),宿主按已真机验证的聚合索引分支解析,下载走直链+SHA256校验(商店插件同款,比Releases的302跳转无校验更稳); 1.1.35: 新增插件内更新:manifest声明updateURL指向GitHub Releases,CI每次编译自动发布Release(tag=v版本号/附件.gnoixplugin),宿主插件管理页点「更新」即可自动下载安装无需手动导入; 1.1.34: 修复别的App抢占音频后后台不续播/锁屏点播放跳掉:中断恢复不再受shouldResume门槛限制(抢占时系统常给false,真机日志只有中断开始无恢复),中断前在播即无条件恢复(对齐音乐插件);began同步isPlaying与锁屏速率为暂停防锁屏误判;多次began用OR累积防覆盖;恢复时重建会话/媒体键/完整锁屏信息/后台保活,缓冲阶段重新起播;锁屏播放暂停键改强播放强暂停不走toggle;回前台兜底续播; 1.1.33: 修复来电/闹钟打断后不恢复播放:新增AVAudioSession.interruption监听,began记录是否在播,ended按shouldResume重新激活会话并play恢复(对齐音乐插件),暂停态不被误唤醒; 1.1.32: 修复已听完音频无法重听(清旧进度从头播放); 1.1.31: 修复详情页「更多」菜单状态行集数重复显示(book.status自带集数时成N集·N集,发现页详情同步修复); 1.1.30: 移除播放失败自动换源(保留下一集预热/源健康统计/测活); 1.1.29: 移除播放页右上角「换源」入口; 1.1.28: 全盘补齐报告发现的问题点:修复openHistory断链(宿主打开历史→书架最近播放)/半屏选集补搜索框+分段标签+倒序/书籍行播放键独立不误跳详情/删死代码showMoreMenu/补定时结束前渐弱(最后10秒降到0)/补章节规则ChapterRuleSheet(正则匹配·过滤·清洗·排除)/补批量预缓存PrecacheSheet(从上次听过的下一集缓存N集但不入已下载列表)/补导航播报闪避(secondary audio hint压低音量)/补摇一摇重新计时ShakeDetector(CoreMotion)/音量增强已达500%; 1.1.27: 按5.8.1 IPA源码核对已下载跳转:点已下载的书进整页详情目录(非简化章节列表),章节右侧显示橙色对勾并进入时从下载记录加载已下载集,对齐官方DownloadedList.onTapGesture到BookDetailScreen; 1.1.26: 已下载页对齐5.8.1:从章节平铺改为按书聚合卡片(封面/书名/来源/已下载N集·大小·共M集/右侧垃圾桶删整本),顶部共占用X MB·卸载应用时会一起删除+暂停全部(可真实中断批量下载),点书卡片进章节列表,去掉多余标题栏; 1.1.25: 修复继续播放串书:底部迷你条播别的书时点另一本有记录的书继续播放,旧逻辑误用全局当前集URL匹配不到而回退第一集,现在当前集只有确实属于本书才优先否则从本书最近播放记录续播; 1.1.24: 修复播放按钮文案:按播放记录区分,没播放过显示开始播放,有播放记录才显示继续播放(对齐5.8.1),分流与页面结构不变; 1.1.23: 按用户要求不改分流:恢复v1.1.21分流路由(正在播→整页目录FullChapterListView,没在播→BookDetailView),只把没在播进的BookDetailView页面本身改成5.8.1整页样式(封面/简介/继续播放/上次听到/共N集+准星搜索倒序/分段标签/无序号目录/底部仅迷你条),不再是无敌剑域旧封面页,分流逻辑一律不动; 全屏详情页补齐成5.8.1整页:顶部加封面/书名/作者/演播/状态/来源胶囊/简介/继续播放按钮/上次听到第N集,共N集+准星/搜索/倒序从导航栏移入页内,与分段标签/章节列表/底部迷你条合成一整页; 修正详情页方向看反:5.8.1详情页实为凡人修仙传样式,撤销v1.1.17统一到封面详情页(无敌剑域样式),回退到播放态分流(书架点正在播的书/播放页右上角目录/半屏详情页→全屏整页目录FullChapterListView,未播的书→封面详情页); 启动第一界面有播放记录常驻迷你条,隐藏宿主TabBar只留插件一行; 已听完记录/自动定位当前集/书源测活/后台播放/自动换源/下一集预热/修复搜索并发崩溃/书架合并同名/对齐5.8.1真图")
            newEngines.append(engine)
            // 记录每个源所属插件的脚本，供聚合搜索懒创建独立引擎。
            for src in engine.sources { scriptsBySourceID[src.id] = pkg.scripts }
        }
        self.engines = newEngines
    }

    /// 为单个源创建（或复用）一个独立搜索引擎。
    /// 每个引擎有独立 JSContext + 独立 jsQueue，网络请求互不阻塞，实现真正并发搜索。
    /// 【v1.1.7】公开包装：换源服务需要为单个源取独立引擎搜索同名书。
    public func engineAndSource(for sourceID: String) -> (SstsJSEngine, SstsSource)? {
        makeSearchEngine(for: sourceID)
    }

    private func makeSearchEngine(for sourceID: String) -> (SstsJSEngine, SstsSource)? {
        guard let dataDirectory, let cacheDirectory, let preferences, let logger,
              let scripts = scriptsBySourceID[sourceID] else { return nil }
        let eng: SstsJSEngine
        if let cached = searchEngines[sourceID] {
            eng = cached
        } else {
            eng = SstsJSEngine(moduleID: "audiobook", dataDirectory: dataDirectory,
                               cacheDirectory: cacheDirectory,
                               preferences: preferences, logger: logger)
            eng.loadScripts(scripts)
            searchEngines[sourceID] = eng
        }
        guard let src = eng.sources.first(where: { $0.id == sourceID }) else { return nil }
        return (eng, src)
    }

    // MARK: - 安装 / 卸载

    /// 从 zip 文件导入插件（同名视为升级，覆盖）
    @discardableResult
    public func install(zipURL: URL, logger: GnoixLogging? = nil) throws -> SstsPluginPackage {
        guard let pluginsDirectory else { throw PluginLoadError.unzipFailed("注册表尚未配置") }
        let pkg = try SstsPluginLoader.load(from: zipURL, logger: logger ?? self.logger)
        let fileName = zipURL.lastPathComponent
        let dest = pluginsDirectory.appendingPathComponent(fileName)
        if FileManager.default.fileExists(atPath: dest.path) {
            try? FileManager.default.removeItem(at: dest)
        }
        try FileManager.default.copyItem(at: zipURL, to: dest)

        let meta = InstalledPlugin(fileName: fileName, name: pkg.name, version: pkg.version,
                                   author: pkg.author, pluginDescription: pkg.pluginDescription)
        installed.removeAll { $0.fileName == fileName }
        installed.append(meta)
        saveMetadata()
        rebuildEngines()
        return pkg
    }

    /// 从网址导入（ssts 支持「从网址导入」）
    @discardableResult
    public func install(remoteURL: URL, logger: GnoixLogging? = nil) async throws -> SstsPluginPackage {
        let (data, response) = try await URLSession.shared.data(from: remoteURL)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw PluginLoadError.unzipFailed("下载失败 HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).zip")
        try data.write(to: temp)
        defer { try? FileManager.default.removeItem(at: temp) }
        return try install(zipURL: temp, logger: logger)
    }

    public func uninstall(_ plugin: InstalledPlugin) {
        guard let pluginsDirectory else { return }
        let url = pluginsDirectory.appendingPathComponent(plugin.fileName)
        // 即使文件删除失败（如 iOS 文件保护占用），也要移除元数据并重建引擎，
        // 否则插件会一直"删不掉"。用 rename 到临时名再删，规避文件占用。
        if FileManager.default.fileExists(atPath: url.path) {
            if (try? FileManager.default.removeItem(at: url)) == nil {
                let tmp = pluginsDirectory.appendingPathComponent(".\(UUID().uuidString).deleted")
                try? FileManager.default.moveItem(at: url, to: tmp)
                try? FileManager.default.removeItem(at: tmp)
            }
        }
        installed.removeAll { $0.fileName == plugin.fileName }
        saveMetadata()
        rebuildEngines()
        // 源数量变化会经 objectWillChange 通知发现页刷新（CategoryBrowserView 已监听）
        objectWillChange.send()
    }

    public func setSource(_ id: String, enabled: Bool) {
        if enabled {
            disabledSourceIDs.remove(id)
            // 【v1.1.7】手动重新启用：清零连续失败计数（避免立刻又被自动禁用）
            if var r = failureRecords[id] { r.failures = 0; failureRecords[id] = r; saveFailureRecords() }
        } else {
            disabledSourceIDs.insert(id)
        }
        preferences?.set(disabledSourceIDs.sorted().joined(separator: ","), forKey: "audiobook.disabledSources")
    }

    public func source(byID id: String) -> SstsSource? { allSources.first { $0.id == id } }

    /// 【v1.2.0】单源搜索：返回该源对关键词的搜索结果。
    /// 供书籍详情页封面兜底——念音网等 guoguo 系的 bookDetail 不返回封面，
    /// 只有 search/categoryPage 的 img.absUrl('src') 才有真实封面地址。
    public func search(sourceID: String, keywords: String, page: Int = 1) -> SstsSearchResult {
        guard let source = source(byID: sourceID) else { return SstsSearchResult() }
        return source.engine.search(source, keywords: keywords, page: page)
    }

    /// 【v1.6.0】取封面的防盗链 header（对齐 5.8.1 CoverScraper）。
    /// 在后台 jsQueue 上调用源脚本 coverHeaders(coverUrl)。
    public func coverHeaders(sourceID: String, coverURL: String) -> [String: String]? {
        guard let source = source(byID: sourceID) else { return nil }
        return source.engine.coverHeaders(source, coverURL: coverURL)
    }

    // MARK: - 聚合搜索

    /// 多源并发搜索（各源在各自 jsQueue 上同步执行）。
    /// 关键：不能等所有源都跑完才返回——部分源会卡在 WebView/网络（最长 25 秒），
    /// 40 个源串行共用一个 JSContext，全部跑完可能要几分钟，界面一直"正在搜索…"。
    /// 改为 for-await 逐个交付：每完成一个源就立即回调 onResult，UI 首个结果即可显示。
    /// 【v1.6.0】单个源搜索结果汇总（供搜索页统计与筛选）
    public struct SearchOutcome {
        public let source: SstsSource
        public let count: Int
        public let failed: Bool
        public init(source: SstsSource, count: Int, failed: Bool) {
            self.source = source; self.count = count; self.failed = failed
        }
    }

    public func aggregateSearch(keywords: String, page: Int = 1,
                                onResult: (@MainActor (SstsSource, SstsSearchResult) -> Void)? = nil,
                                onOutcome: (@MainActor (SearchOutcome) -> Void)? = nil,
                                onFinish: (@MainActor () -> Void)? = nil) async {
        let sources = searchableSources
        guard !sources.isEmpty else { await MainActor.run { onFinish?() }; return }

        // 关键：先在主线程为每个源备好独立引擎与对应的源对象。
        // 每个引擎有独立 jsQueue，于是 40 个源的网络请求真正并发，不再排队十几分钟。
        var prepared: [(display: SstsSource, engine: SstsJSEngine, src: SstsSource)] = []
        for display in sources {
            if let (eng, src) = makeSearchEngine(for: display.id) {
                prepared.append((display, eng, src))
            }
        }
        let totalSources = prepared.count

        await withTaskGroup(of: (SstsSource, SstsSearchResult, Bool).self) { group in
            for item in prepared {
                group.addTask {
                    let result = item.engine.search(item.src, keywords: keywords, page: page)
                    let failed = result.books.isEmpty
                    return (item.display, result, failed)
                }
            }
            for await (source, result, failed) in group {
                onOutcome?(SearchOutcome(source: source, count: result.books.count, failed: failed))
                if !failed { onResult?(source, result) }
            }
        }
        _ = totalSources
        onFinish?()
    }

    // MARK: - 【v1.1.9】主动批量测活（对齐官方 NovelPlugin.HealthProbeSessionManager）

    /// 单个源的测活结果
    public struct ProbeResult: Identifiable {
        public let id: String
        public let name: String
        public let ok: Bool
        public let count: Int
        public init(id: String, name: String, ok: Bool, count: Int) {
            self.id = id; self.name = name; self.ok = ok; self.count = count
        }
    }

    /// 并发探测所有启用源：用一个通用关键词搜索，能返回结果即视为可用。
    /// 复用 aggregateSearch 的独立引擎并发基座，避免坏源串行拖慢；每个源完成即回写成功/失败统计。
    public func probeAll(keyword: String = "有声",
                         onResult: (@MainActor (ProbeResult) -> Void)? = nil,
                         onFinish: (@MainActor () -> Void)? = nil) async {
        await aggregateSearch(keywords: keyword, page: 1, onOutcome: { outcome in
            let ok = !outcome.failed
            if ok {
                self.recordSuccess(sourceID: outcome.source.id)
            } else {
                self.recordFailure(sourceID: outcome.source.id, reason: "测活无结果")
            }
            onResult?(ProbeResult(id: outcome.source.id, name: outcome.source.name,
                                  ok: ok, count: outcome.count))
        }, onFinish: {
            onFinish?()
        })
    }
}
