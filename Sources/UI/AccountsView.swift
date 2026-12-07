import SwiftUI
import WebKit

/// 【v1.5.0】账号与登录：对齐 5.8.1 SourceAccount / Accounts。
/// 部分书源需要先在网站登录才能搜索/播放；这里列出各源站点，用 WebView 打开供登录，
/// 登录态由 WKWebView 的 Cookie 持久化在宿主 WebView 存储中。
struct AccountsView: View {
    @EnvironmentObject private var registry: SourceRegistry
    @State private var showLogin = false
    @State private var loginURL: URL?
    @State private var loginName = "站点登录"

    var body: some View {
        List {
            Section {
                Text("若某个源搜索不到或提示需要验证，可在此打开其站点登录。登录状态由系统 WebView 保存。")
                    .font(.caption).foregroundColor(.secondary)
            }
            Section("书源站点（\(registry.allSources.count)）") {
                ForEach(registry.allSources, id: \.id) { source in
                    Button {
                        if let u = URL(string: source.url) {
                            loginURL = u
                            loginName = source.name
                            showLogin = true
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "globe").foregroundColor(.orange)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(source.name).font(.subheadline)
                                Text(source.url).font(.caption2).foregroundColor(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(source.url.isEmpty)
                }
                if registry.allSources.isEmpty {
                    Text("尚未安装书源插件").foregroundColor(.secondary)
                }
            }
        }
        .navigationTitle("账号与登录")
        .sheet(isPresented: $showLogin) {
            if let url = loginURL {
                AccountLoginSheet(url: url, title: loginName)
            }
        }
    }
}

private struct AccountLoginSheet: View {
    let url: URL
    let title: String
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            AccountWebView(url: url)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
                }
        }
    }
}

/// 持久化 Cookie 的 WKWebView（登录态跨弹层保留）
private struct AccountWebView: UIViewRepresentable {
    let url: URL
    func makeUIView(context: Context) -> WKWebView {
        let web = WKWebView(frame: .zero)
        web.load(URLRequest(url: url))
        return web
    }
    func updateUIView(_ web: WKWebView, context: Context) {}
}
