import Foundation
import JavaScriptCore
import SwiftSoup

/// ssts 脚本里的 DOM 元素包装：把 SwiftSoup 的 Element 包装成 JS 对象，
/// 提供与 ssts 插件指南第 7 节完全一致的方法：
/// select / first / exists / text / ownText / attr / absUrl / html / outerHtml / tag / hasClass / children / parent / byId
///
/// 关键行为：first() 找不到元素时返回一个"空元素"，继续链式调用返回空串而不崩溃。
///
/// 【根因修复】每个导出的 JS 方法都必须**强捕获**包装对象本身。
/// 之前所有 block 用 `[weak self]`，而这些包装对象是临时创建的
/// （`SSTSDOMElement(...).asJSValue()` 返回后原对象无人强持有），
/// 导致 JS 调用 `doc.first('.nav').select('a')` 时 self 已释放，
/// `guard let self` 全部失败 → 返回空数组 → 绝大多数依赖 DOM 解析的书源
/// 的 categoryMenus/search/bookDetail 全部为空，发现页"该源没有分类"。
/// 改为强捕获后，JSValue 持有 block、block 持有包装对象，生命周期与 JS 对象一致；
/// 包装对象不持有 block，因此不会循环引用。
public final class SSTSDOMElement: @unchecked Sendable {
    private let element: Element?
    private let document: Document?
    private let baseURL: String
    private weak var context: JSContext?

    init(element: Element?, document: Document? = nil, baseURL: String, context: JSContext) {
        self.element = element
        self.document = document
        self.baseURL = baseURL
        self.context = context
    }

    /// 生成一个可交给 JS 使用的对象（每个方法都是 @convention(block)）
    func asJSValue() -> JSValue {
        guard let context else { return JSValue(newObjectIn: JSContext())! }
        let obj = JSValue(newObjectIn: context)!

        // 强引用自身：block 捕获 self（而非 weak self），确保链式调用期间对象存活。
        let sel: @convention(block) (String) -> JSValue = { selector in
            guard let el = self.element else { return JSValue(newArrayIn: context)! }
            let kids = (try? el.select(selector).array()) ?? []
            let arr = JSValue(newArrayIn: context)!
            for (i, kid) in kids.enumerated() {
                arr.setObject(SSTSDOMElement(element: kid, baseURL: self.baseURL, context: context).asJSValue(), atIndexedSubscript: i)
            }
            return arr
        }
        obj.setObject(sel, forKeyedSubscript: "select" as NSString)

        let first: @convention(block) (String) -> JSValue = { selector in
            if let el = self.element, let found = try? el.select(selector).first() {
                return SSTSDOMElement(element: found, baseURL: self.baseURL, context: context).asJSValue()
            }
            return SSTSDOMElement(element: nil, baseURL: self.baseURL, context: context).asJSValue()
        }
        obj.setObject(first, forKeyedSubscript: "first" as NSString)

        let exists: @convention(block) () -> Bool = { self.element != nil }
        obj.setObject(exists, forKeyedSubscript: "exists" as NSString)

        let text: @convention(block) () -> String = {
            guard let el = self.element else { return "" }
            return ((try? el.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        obj.setObject(text, forKeyedSubscript: "text" as NSString)

        let ownText: @convention(block) () -> String = {
            guard let el = self.element else { return "" }
            return ((try? el.ownText()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        obj.setObject(ownText, forKeyedSubscript: "ownText" as NSString)

        let attr: @convention(block) (String) -> String = { name in
            guard let el = self.element else { return "" }
            return (try? el.attr(name)) ?? ""
        }
        obj.setObject(attr, forKeyedSubscript: "attr" as NSString)

        let absUrl: @convention(block) (String) -> String = { name in
            guard let el = self.element else { return "" }
            let raw = (try? el.attr(name)) ?? ""
            if raw.isEmpty { return "" }
            return SSTSDOMElement.absolute(raw, base: self.baseURL)
        }
        obj.setObject(absUrl, forKeyedSubscript: "absUrl" as NSString)

        let html: @convention(block) () -> String = {
            guard let el = self.element else { return "" }
            return (try? el.html()) ?? ""
        }
        obj.setObject(html, forKeyedSubscript: "html" as NSString)

        let outerHtml: @convention(block) () -> String = {
            guard let el = self.element else { return "" }
            return (try? el.outerHtml()) ?? ""
        }
        obj.setObject(outerHtml, forKeyedSubscript: "outerHtml" as NSString)

        let tag: @convention(block) () -> String = { self.element?.tagName() ?? "" }
        obj.setObject(tag, forKeyedSubscript: "tag" as NSString)

        let hasClass: @convention(block) (String) -> Bool = { name in
            self.element?.hasClass(name) ?? false
        }
        obj.setObject(hasClass, forKeyedSubscript: "hasClass" as NSString)

        let children: @convention(block) () -> JSValue = {
            guard let el = self.element else { return JSValue(newArrayIn: context)! }
            let kids = el.children().array()
            let arr = JSValue(newArrayIn: context)!
            for (i, kid) in kids.enumerated() {
                arr.setObject(SSTSDOMElement(element: kid, baseURL: self.baseURL, context: context).asJSValue(), atIndexedSubscript: i)
            }
            return arr
        }
        obj.setObject(children, forKeyedSubscript: "children" as NSString)

        let parent: @convention(block) () -> JSValue = {
            guard let p = self.element?.parent() else { return JSValue(newObjectIn: context)! }
            return SSTSDOMElement(element: p, baseURL: self.baseURL, context: context).asJSValue()
        }
        obj.setObject(parent, forKeyedSubscript: "parent" as NSString)

        let byId: @convention(block) (String) -> JSValue = { identifier in
            let root = self.document ?? self.element
            let found = try? root?.getElementById(identifier)
            return SSTSDOMElement(element: found, baseURL: self.baseURL, context: context).asJSValue()
        }
        obj.setObject(byId, forKeyedSubscript: "byId" as NSString)

        return obj
    }

    /// 把相对地址拼成绝对地址（对齐 jsoup absUrl 行为）
    static func absolute(_ raw: String, base: String) -> String {
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") || raw.hasPrefix("data:") { return raw }
        if raw.hasPrefix("//") { return "https:" + raw }
        guard let baseURL = URL(string: base) else { return raw }
        return URL(string: raw, relativeTo: baseURL)?.absoluteString ?? raw
    }
}
