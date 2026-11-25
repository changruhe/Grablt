import SwiftUI
import WebKit

/// 小红书登录 Cookie 存储
final class LoginStore: ObservableObject {
    static let shared = LoginStore()
    @Published private(set) var isLoggedIn = false
    private let defaults = UserDefaults.standard

    private init() {
        isLoggedIn = cookies(for: .xiaohongshu) != nil
    }

    func cookies(for platform: Platform) -> String? {
        defaults.string(forKey: "grabit.login.cookie.\(platform.rawValue)")
    }

    func save(_ platform: Platform, cookies: String) {
        defaults.set(cookies, forKey: "grabit.login.cookie.\(platform.rawValue)")
        isLoggedIn = true
    }

    func logout() {
        defaults.removeObject(forKey: "grabit.login.cookie.\(Platform.xiaohongshu.rawValue)")
        isLoggedIn = false
        WKWebsiteDataStore.default().fetchDataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()) { records in
            let hits = records.filter { $0.displayName.contains("xiaohongshu.com") }
            if !hits.isEmpty {
                WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: hits, completionHandler: {})
            }
        }
    }
}

/// 登录页（Tab）
struct LoginView: View {
    @ObservedObject private var store = LoginStore.shared
    @State private var showLogin = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Spacer()
                // 平台登录行：未登录显示品牌色按钮；已登录置灰 + 右侧注销（后续可在此下方追加抖音/快手）
                HStack(spacing: 12) {
                    Button {
                        hapticTap(.medium)
                        showLogin = true
                    } label: {
                        HStack(spacing: 8) {
                            Image("XhsLogo")
                                .renderingMode(.template)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 22, height: 22)
                            Text(store.isLoggedIn ? "小红书已登录" : "登录小红书")
                                .font(.headline)
                        }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(store.isLoggedIn ? Color(.systemGray4) : Color(hex: "FF2442"))
                            .foregroundStyle(store.isLoggedIn ? Color.secondary : .white)
                            .clipShape(.rect(cornerRadius: 14))
                    }
                    .disabled(store.isLoggedIn)

                    if store.isLoggedIn {
                        Button {
                            hapticTap(.light)
                            store.logout()
                        } label: {
                            Text("注销")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.red)
                                .padding(.horizontal, 6)
                        }
                        .buttonStyle(.borderless)
                    }
                }
                Text("登录后下载图片时自动获取无水印原图")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(24)
            .navigationTitle("登录")
            .sheet(isPresented: $showLogin) {
                LoginSheet()
            }
        }
    }
}

/// 登录弹窗（全屏 WebView，不遮挡二维码）
struct LoginSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            LoginWebView(onDetected: { cookieHeader in
                LoginStore.shared.save(.xiaohongshu, cookies: cookieHeader)
                dismiss()
            })
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle("登录小红书")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") {
                        hapticTap(.light)
                        dismiss()
                    }
                }
            }
        }
    }
}

struct LoginWebView: UIViewRepresentable {
    let onDetected: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onDetected: onDetected)
    }

    func makeUIView(context: Context) -> WKWebView {
        let wv = WKWebView(frame: .zero, configuration: context.coordinator.webConfig)
        wv.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
        context.coordinator.webView = wv
        wv.navigationDelegate = context.coordinator
        wv.load(URLRequest(url: URL(string: "https://www.xiaohongshu.com/login")!))
        return wv
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onDetected: (String) -> Void
        weak var webView: WKWebView?

        init(onDetected: @escaping (String) -> Void) {
            self.onDetected = onDetected
        }

        var webConfig: WKWebViewConfiguration {
            let c = WKWebViewConfiguration()
            c.websiteDataStore = .default()
            return c
        }

        /// 登录成功后页面会离开 /login，此时采集 Cookie（最可靠，不会误判访客态）
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let url = webView.url?.absoluteString ?? ""
            guard url.contains("xiaohongshu.com"), !url.contains("/login") else { return }
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { [weak self] cookies in
                let domainCookies = cookies.filter { $0.domain.contains("xiaohongshu.com") }
                guard domainCookies.contains(where: { $0.name == "web_session" }) else { return }
                let header = domainCookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
                DispatchQueue.main.async {
                    self?.onDetected(header)
                }
            }
        }
    }
}
