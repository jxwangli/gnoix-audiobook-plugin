import Foundation

/// 【v1.1.28】章节规则（对齐 5.8.1 ChapterRuleSheet / TXT 分章规则）。
/// 官方用自定义正则匹配章节标题来分章/清洗；插件里的书由书源解析章节，
/// 因此把规则落点做成「按正则匹配章节标题 → 过滤 / 清洗标题 / 排除」，
/// 只影响目录显示，不改变章节 URL（播放/下载/进度完全不受影响）。
public struct ChapterRule: Codable, Equatable {
    public var pattern: String = ""        // 正则表达式
    public var mode: Int = 0               // 0=关闭 1=只显示匹配 2=提取捕获组作标题(清洗) 3=排除匹配
    public var captureGroup: Int = 1       // mode=2 时取第几个捕获组（0=整段）
    public var caseInsensitive: Bool = true

    public init() {}
}

/// 按 itemID（sourceID||bookUrl）持久化章节规则。
public final class ChapterRuleStore: ObservableObject {
    public static let shared = ChapterRuleStore()

    @Published public private(set) var rules: [String: ChapterRule] = [:]
    private var fileURL: URL?

    public init() {}

    public func configure(dataDirectory: URL) {
        self.fileURL = dataDirectory.appendingPathComponent("chapterRules.json")
        load()
    }

    private func load() {
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let map = try? JSONDecoder().decode([String: ChapterRule].self, from: data) else { return }
        self.rules = map
    }

    private func save() {
        guard let fileURL, let data = try? JSONEncoder().encode(rules) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    public func rule(for itemID: String) -> ChapterRule {
        rules[itemID] ?? ChapterRule()
    }

    public func setRule(_ rule: ChapterRule, for itemID: String) {
        if rule.mode == 0 || rule.pattern.isEmpty {
            rules.removeValue(forKey: itemID)
        } else {
            rules[itemID] = rule
        }
        save()
        objectWillChange.send()
    }

    public func clearRule(for itemID: String) {
        rules.removeValue(forKey: itemID)
        save()
        objectWillChange.send()
    }

    private func regex(for rule: ChapterRule) -> NSRegularExpression? {
        guard !rule.pattern.isEmpty else { return nil }
        var opts: NSRegularExpression.Options = []
        if rule.caseInsensitive { opts.insert(.caseInsensitive) }
        return try? NSRegularExpression(pattern: rule.pattern, options: opts)
    }

    /// 规则是否合法（正则可编译）。供 UI 实时提示。
    public func isValid(_ rule: ChapterRule) -> Bool {
        guard rule.mode != 0, !rule.pattern.isEmpty else { return false }
        return regex(for: rule) != nil
    }

    /// 应用规则到章节列表：只改显示标题/过滤条目，URL 不变。
    public func apply(_ itemID: String, to episodes: [SstsEpisode]) -> [SstsEpisode] {
        let rule = rule(for: itemID)
        guard rule.mode != 0, let regex = regex(for: rule) else { return episodes }
        let nsRange = { (s: String) -> NSRange in NSRange(location: 0, length: (s as NSString).length) }

        switch rule.mode {
        case 1:  // 只显示标题匹配的章节
            return episodes.filter { ep in
                regex.firstMatch(in: ep.title, options: [], range: nsRange(ep.title)) != nil
            }
        case 2:  // 提取捕获组作为标题（清洗）
            return episodes.map { ep in
                var e = ep
                guard let match = regex.firstMatch(in: ep.title, options: [], range: nsRange(ep.title)),
                      match.numberOfRanges > rule.captureGroup else { return e }
                let r = match.range(at: rule.captureGroup)
                if let swiftRange = Range(r, in: ep.title) {
                    let extracted = String(ep.title[swiftRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !extracted.isEmpty { e.title = extracted }
                }
                return e
            }
        case 3:  // 排除匹配的章节（如去掉广告/预告）
            return episodes.filter { ep in
                regex.firstMatch(in: ep.title, options: [], range: nsRange(ep.title)) == nil
            }
        default:
            return episodes
        }
    }

    /// 预览：返回匹配规则的章节标题（前 8 条），供 Sheet 实时展示。
    public func preview(_ rule: ChapterRule, on episodes: [SstsEpisode]) -> (matched: Int, total: Int, samples: [String]) {
        guard rule.mode != 0, let regex = regex(for: rule) else {
            return (0, episodes.count, [])
        }
        let nsRange = { (s: String) -> NSRange in NSRange(location: 0, length: (s as NSString).length) }
        var matched = 0
        var samples: [String] = []
        for ep in episodes {
            guard let m = regex.firstMatch(in: ep.title, options: [], range: nsRange(ep.title)) else { continue }
            matched += 1
            if samples.count < 8 {
                if rule.mode == 2, m.numberOfRanges > rule.captureGroup,
                   let sr = Range(m.range(at: rule.captureGroup), in: ep.title) {
                    samples.append(String(ep.title[sr]).trimmingCharacters(in: .whitespacesAndNewlines))
                } else {
                    samples.append(ep.title)
                }
            }
        }
        return (matched, episodes.count, samples)
    }
}
