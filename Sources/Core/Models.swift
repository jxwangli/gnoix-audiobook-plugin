import Foundation

// MARK: - 与 ssts 插件脚本对齐的数据结构
// 字段名与 ssts 插件开发指南保持一致（coverUrl/bookUrl/title 等），
// 这样现有 ssts 源脚本的返回结构可零修改直接使用。

/// 书（源脚本 search/categoryPage 返回的元素）
public struct SstsBook: Codable, Identifiable, Hashable {
    public var id: String { bookUrl }
    public var coverUrl: String
    public var bookUrl: String
    public var title: String
    public var author: String
    public var artist: String
    public var intro: String
    public var status: String

    public init(coverUrl: String = "", bookUrl: String = "", title: String = "",
                author: String = "", artist: String = "", intro: String = "", status: String = "") {
        self.coverUrl = coverUrl
        self.bookUrl = bookUrl
        self.title = title
        self.author = author
        self.artist = artist
        self.intro = intro
        self.status = status
    }
}

/// 章节 / 电台节目
public struct SstsEpisode: Codable, Identifiable, Hashable {
    public var id: String { url }
    public var title: String
    public var url: String
    public var isFree: Bool
    public var live: Bool
    public var broadcastDate: String
    public var startTime: Int64

    public init(title: String = "", url: String = "", isFree: Bool = true, live: Bool = false,
                broadcastDate: String = "", startTime: Int64 = 0) {
        self.title = title
        self.url = url
        self.isFree = isFree
        self.live = live
        self.broadcastDate = broadcastDate
        self.startTime = startTime
    }
}

/// 书本详情（bookDetail 返回）
public struct SstsBookDetail: Codable {
    public var episodes: [SstsEpisode]
    public var intro: String
    public var author: String
    public var artist: String
    public var coverUrl: String
    public var title: String
    public var status: String

    public init(episodes: [SstsEpisode] = [], intro: String = "", author: String = "",
                artist: String = "", coverUrl: String = "", title: String = "", status: String = "") {
        self.episodes = episodes
        self.intro = intro
        self.author = author
        self.artist = artist
        self.coverUrl = coverUrl
        self.title = title
        self.status = status
    }
}

/// 分类菜单（categoryMenus 返回）
public struct SstsCategoryMenu: Codable {
    public var title: String
    public var tabs: [SstsCategoryTab]
    public init(title: String = "", tabs: [SstsCategoryTab] = []) {
        self.title = title; self.tabs = tabs
    }
}
public struct SstsCategoryTab: Codable, Identifiable, Hashable {
    public var id: String { url }
    public var title: String
    public var url: String
    public init(title: String = "", url: String = "") { self.title = title; self.url = url }
}

/// 搜索结果
public struct SstsSearchResult {
    public var books: [SstsBook]
    public var totalPage: Int
    public init(books: [SstsBook] = [], totalPage: Int = 1) {
        self.books = books; self.totalPage = totalPage
    }
}

/// 分类页结果
public struct SstsCategoryResult {
    public var books: [SstsBook]
    public var currentPage: Int
    public var totalPage: Int
    public var nextUrl: String
    public init(books: [SstsBook] = [], currentPage: Int = 1, totalPage: Int = 1, nextUrl: String = "") {
        self.books = books; self.currentPage = currentPage; self.totalPage = totalPage; self.nextUrl = nextUrl
    }
}

/// 一个已安装的 ssts 源（运行时从 JS 对象解析出的方法集合）
public final class SstsSource: ObservableObject, Identifiable, @unchecked Sendable {
    public let id: String
    public let name: String
    public let url: String
    public let sourceDescription: String
    public let group: String
    public let multipleEpisodePages: Bool
    public var enabledByDefault: Bool
    public var hasLogin: Bool = false   // 【v1.6.0】源是否定义 loginUrl（需人机验证）

    /// 源脚本注册时的 JS 对象（由 JSEngine 持有，方法调用回到同一个上下文）
    internal let scriptObject: JSValueRef
    internal let engine: SstsJSEngine

    public init(id: String, name: String, url: String, description: String, group: String,
                multipleEpisodePages: Bool, enabledByDefault: Bool,
                scriptObject: JSValueRef, engine: SstsJSEngine) {
        self.id = id
        self.name = name
        self.url = url
        self.sourceDescription = description
        self.group = group
        self.multipleEpisodePages = multipleEpisodePages
        self.enabledByDefault = enabledByDefault
        self.scriptObject = scriptObject
        self.engine = engine
    }
}
