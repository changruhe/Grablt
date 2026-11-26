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

/// 设置页：原生设置列表样式，登录管理分区（后续可追加抖音/快手）
struct SettingsView: View {
    @ObservedObject private var store = LoginStore.shared
    @State private var showLogin = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button {
                        hapticTap(.medium)
                        if store.isLoggedIn {
                            store.logout()
                        } else {
                            showLogin = true
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Image("XhsLogo")
                                .renderingMode(.template)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 22, height: 22)
                                .foregroundStyle(Color(hex: "FF2442"))
                            Text(store.isLoggedIn ? "注销" : "小红书登录")
                                .font(.body)
                                .foregroundStyle(store.isLoggedIn ? Color.red : .primary)
                            Spacer()
                            if !store.isLoggedIn {
                                Image(systemName: "chevron.right")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                } header: {
                    Text("登录管理")
                } footer: {
                    Text("登录后下载图片时自动获取无水印图片")
                }
            }
            .navigationTitle("设置")
            .sheet(isPresented: $showLogin) {
                LoginSheet()
            }
            .overlay(alignment: .bottom) {
                Text("当前版本：V\(Self.appVersion)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 16)
            }
        }
    }

    private static var appVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? ""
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
            .overlay(alignment: .top) {
                // 顶部小悬浮提示：不挡中部二维码，也不拦截点击
                Text("请截图登录二维码，在小红书APP中扫码登录")
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.thinMaterial, in: Capsule())
                    .padding(.top, 8)
                    .allowsHitTesting(false)
            }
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
