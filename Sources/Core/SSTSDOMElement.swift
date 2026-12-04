import Foundation
import JavaScriptCore
import SwiftSoup

/// ssts 脚本里的 DOM 元素包装：把 SwiftSoup 的 Element 包装成 JS 对象，
/// 提供与 ssts 插件指南第 7 节完全一致的方法：
/// select / first / exists / text / ownText / attr / absUrl / html / outerHtml / tag / hasClass / children / parent / byId
///
/// 关键行为：first() 找不到元素时返回一个"空元素"，继续链式调用返回空串而不崩溃。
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

        let sel: @convention(block) (String) -> JSValue = { [weak self] selector in
            guard let self, let el = self.element else { return JSValue(newArrayIn: context)! }
            let kids = (try? el.select(selector).array()) ?? []
            let arr = JSValue(newArrayIn: context)!
            for (i, kid) in kids.enumerated() {
                arr.setObject(SSTSDOMElement(element: kid, baseURL: self.baseURL, context: context).asJSValue(), atIndexedSubscript: i)
            }
            return arr
        }
        obj.setObject(sel, forKeyedSubscript: "select" as NSString)

        let first: @convention(block) (String) -> JSValue = { [weak self] selector in
            guard let self else { return JSValue(newObjectIn: context)! }
            if let el = self.element, let found = try? el.select(selector).first() {
                return SSTSDOMElement(element: found, baseURL: self.baseURL, context: context).asJSValue()
            }
            return SSTSDOMElement(element: nil, baseURL: self.baseURL, context: context).asJSValue()
        }
        obj.setObject(first, forKeyedSubscript: "first" as NSString)

        let exists: @convention(block) () -> Bool = { [weak self] in self?.element != nil }
        obj.setObject(exists, forKeyedSubscript: "exists" as NSString)

        let text: @convention(block) () -> String = { [weak self] in
            guard let el = self?.element else { return "" }
            return ((try? el.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        obj.setObject(text, forKeyedSubscript: "text" as NSString)

        let ownText: @convention(block) () -> String = { [weak self] in
            guard let el = self?.element else { return "" }
            return ((try? el.ownText()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        obj.setObject(ownText, forKeyedSubscript: "ownText" as NSString)

        let attr: @convention(block) (String) -> String = { [weak self] name in
            guard let el = self?.element else { return "" }
            return (try? el.attr(name)) ?? ""
        }
        obj.setObject(attr, forKeyedSubscript: "attr" as NSString)

        let absUrl: @convention(block) (String) -> String = { [weak self] name in
            guard let self, let el = self.element else { return "" }
            let raw = (try? el.attr(name)) ?? ""
            if raw.isEmpty { return "" }
            return SSTSDOMElement.absolute(raw, base: self.baseURL)
        }
        obj.setObject(absUrl, forKeyedSubscript: "absUrl" as NSString)

        let html: @convention(block) () -> String = { [weak self] in
            guard let el = self?.element else { return "" }
            return (try? el.html()) ?? ""
        }
        obj.setObject(html, forKeyedSubscript: "html" as NSString)

        let outerHtml: @convention(block) () -> String = { [weak self] in
            guard let el = self?.element else { return "" }
            return (try? el.outerHtml()) ?? ""
        }
        obj.setObject(outerHtml, forKeyedSubscript: "outerHtml" as NSString)

        let tag: @convention(block) () -> String = { [weak self] in self?.element?.tagName() ?? "" }
        obj.setObject(tag, forKeyedSubscript: "tag" as NSString)

        let hasClass: @convention(block) (String) -> Bool = { [weak self] name in
            self?.element?.hasClass(name) ?? false
        }
        obj.setObject(hasClass, forKeyedSubscript: "hasClass" as NSString)

        let children: @convention(block) () -> JSValue = { [weak self] in
            guard let self, let el = self.element else { return JSValue(newArrayIn: context)! }
            let kids = el.children().array()
            let arr = JSValue(newArrayIn: context)!
            for (i, kid) in kids.enumerated() {
                arr.setObject(SSTSDOMElement(element: kid, baseURL: self.baseURL, context: context).asJSValue(), atIndexedSubscript: i)
            }
            return arr
        }
        obj.setObject(children, forKeyedSubscript: "children" as NSString)

        let parent: @convention(block) () -> JSValue = { [weak self] in
            guard let self, let p = self.element?.parent() else { return JSValue(newObjectIn: context)! }
            return SSTSDOMElement(element: p, baseURL: self.baseURL, context: context).asJSValue()
        }
        obj.setObject(parent, forKeyedSubscript: "parent" as NSString)

        let byId: @convention(block) (String) -> JSValue = { [weak self] identifier in
            guard let self else { return JSValue(newObjectIn: context)! }
            let root = self.document ?? self.element
            let found = try? root?.getElementById(identifier)
            return SSTSDOMElement(element: found, baseURL: self.baseURL, context: context).asJSValue()
        }
        obj.setObject(byId, forKeyedSubscript: "byId" as NSString)

        return obj
    }

    private func emptyArray(in context: JSContext) -> JSValue { JSValue(newArrayIn: context)! }

    /// 把相对地址拼成绝对地址（对齐 jsoup absUrl 行为）
    static func absolute(_ raw: String, base: String) -> String {
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") || raw.hasPrefix("data:") { return raw }
        if raw.hasPrefix("//") { return "https:" + raw }
        guard let baseURL = URL(string: base) else { return raw }
        return URL(string: raw, relativeTo: baseURL)?.absoluteString ?? raw
    }
}
