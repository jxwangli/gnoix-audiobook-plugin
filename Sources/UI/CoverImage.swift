import SwiftUI
import UIKit

/// 【v1.6.0】通用封面视图：对齐 5.8.1 CoverScraper。
/// 由于 5.7 源封面普遍需要 Referer 防盗链，直接用 AsyncImage 会全部失败显示占位图。
/// 本视图先从 registry 取源脚本的 coverHeaders，带 header 下载封面到本地缓存后显示。
/// 失败时显示渐变色 + 书名首字的占位封面（对齐官方无封面时的表现）。
struct CoverImage: View {
    let url: String
    let sourceID: String
    let fallbackTitle: String
    @EnvironmentObject private var registry: SourceRegistry
    @State private var localURL: URL?
    @State private var loaded = false

    init(url: String, sourceID: String = "", fallbackTitle: String = "") {
        self.url = url
        self.sourceID = sourceID
        self.fallbackTitle = fallbackTitle
    }

    var body: some View {
        ZStack {
            if let localURL {
                Image(uiImage: UIImage(contentsOfFile: localURL.path) ?? UIImage())
                    .resizable()
                    .scaledToFill()
            } else {
                placeholder
            }
        }
        .task(id: url) {
            guard !url.isEmpty else { loaded = true; return }
            localURL = nil
            // 先取源脚本提供的防盗链 header，再带 header 下载封面
            let headers = sourceID.isEmpty ? nil : registry.coverHeaders(sourceID: sourceID, coverURL: url)
            let local = await CoverLoader.shared.ensureLocal(url: url, headers: headers)
            if let local {
                localURL = local
            }
            loaded = true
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
