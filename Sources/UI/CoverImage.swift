import SwiftUI
import UIKit

/// 【v1.2.0】通用封面视图：对齐 5.8.1 CoverScraper。
/// 修复封面不显示：
///   - 详情页/书架可能先以空 coverUrl 出现，随后异步拿到真实封面；用 .task(id:) 监听 url 变化重新加载。
///   - 带源 coverHeaders + 多 Referer 兜底下载（见 CoverLoader）。
///   - 失败显示渐变 + 书名首字占位（对齐官方无封面表现）。
struct CoverImage: View {
    let url: String
    let sourceID: String
    let fallbackTitle: String
    @EnvironmentObject private var registry: SourceRegistry
    @State private var image: UIImage?
    @State private var currentKey = ""

    init(url: String, sourceID: String = "", fallbackTitle: String = "") {
        self.url = url
        self.sourceID = sourceID
        self.fallbackTitle = fallbackTitle
    }

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                placeholder
            }
        }
        // url 变化（如详情页异步拿到真实封面）会重新触发；key 相同则跳过重复解码
        .task(id: url) {
            let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { image = nil; return }
            let key = trimmed
            if currentKey == key, image != nil { return }
            let headers = sourceID.isEmpty ? nil : registry.coverHeaders(sourceID: sourceID, coverURL: trimmed)
            let local = await CoverLoader.shared.ensureLocal(url: trimmed, headers: headers)
            if let local, let img = UIImage(contentsOfFile: local.path) {
                await MainActor.run { currentKey = key; image = img }
            } else {
                await MainActor.run { image = nil }
            }
        }
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(colors: [.orange.opacity(0.55), .orange.opacity(0.25)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            if fallbackTitle.isEmpty {
                Image(systemName: "book.fill").foregroundColor(.white.opacity(0.85))
            } else {
                Text(String(fallbackTitle.prefix(1)))
                    .font(.largeTitle.bold())
                    .foregroundColor(.white.opacity(0.9))
            }
        }
    }
}
