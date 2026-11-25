import SwiftUI
import WebKit

/// 小红书登录 Cookie 存储 + 登录 WebView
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
        let domains = ["https://xiaohongshu.com", "https://www.xiaohongshu.com"]
        WKWebsiteDataStore.default().fetchDataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()) { records in
            let hits = records.filter { $0.displayName.contains("xiaohongshu.com") }
            if !hits.isEmpty {
                WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: hits, completionHandler: {})
            }
        }
    }
}

/// 登录页（内嵌 WebView 加载小红书桌面登录页，登录成功自动返回）
struct LoginSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = LoginStore.shared
    @State private var sessionValue: String?
    @State private var validating = false

    var body: some View {
        NavigationStack {
            LoginWebView(onDetected: { cookieHeader in
                store.save(.xiaohongshu, cookies: cookieHeader)
                dismiss()
            }, onSessionSeen: { value in
                sessionValue = value
            }, sessionValue: $sessionValue, validating: $validating)
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle("登录小红书")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
            .overlay {
                if validating {
                    VStack(spacing: 8) {
                        ProgressView()
                        Text("验证登录…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(16)
                    .background(.thinMaterial, in: .rect(cornerRadius: 12))
                }
            }
        }
    }
}

struct LoginWebView: UIViewRepresentable {
    let onDetected: (String) -> Void
    let onSessionSeen: (String) -> Void
    @Binding var sessionValue: String?
    @Binding var validating: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(onDetected: onDetected, onSessionSeen: onSessionSeen)
    }

    func makeUIView(context: Context) -> WKWebView {
        let wv = WKWebView(frame: .zero, configuration: context.coordinator.webConfig)
        wv.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
        context.coordinator.webView = wv
        wv.load(URLRequest(url: URL(string: "https://www.xiaohongshu.com/login")!))
        context.coordinator.startPolling()
        return wv
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator {
        let onDetected: (String) -> Void
        let onSessionSeen: (String) -> Void
        var timer: Timer?
        weak var webView: WKWebView?
        private var lastSession: String?

        init(onDetected: @escaping (String) -> Void, onSessionSeen: @escaping (String) -> Void) {
            self.onDetected = onDetected
            self.onSessionSeen = onSessionSeen
        }

        var webConfig: WKWebViewConfiguration {
            let c = WKWebViewConfiguration()
            c.websiteDataStore = .default()
            return c
        }

        func startPolling() {
            timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
                self?.poll()
            }
        }

        private func poll() {
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { [weak self] cookies in
                guard let self else { return }
                let domainCookies = cookies.filter { $0.domain.contains("xiaohongshu.com") }
                let sessionCookie = domainCookies.first { $0.name == "web_session" }
                guard let sessionCookie, self.lastSession == nil || sessionCookie.value != self.lastSession else { return }
                // 访客态也会种 web_session，需验证是否真的过了登录墙
                if sessionCookie.value != self.lastSession {
                    self.lastSession = sessionCookie.value
                    self.onSessionSeen(sessionCookie.value)
                    let header = domainCookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
                    Task { [weak self] in
                        let verified = await Self.verifyLogin(cookies: header)
                        if verified {
                            DispatchQueue.main.async {
                                self?.timer?.invalidate()
                                self?.onDetected(header)
                            }
                        }
                    }
                }
            }
        }

        static func verifyLogin(cookies: String) async -> Bool {
            var request = URLRequest(url: URL(string: "https://www.xiaohongshu.com/explore")!, timeoutInterval: 15)
            request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
            request.setValue(cookies, forHTTPHeaderField: "Cookie")
            guard let (_, response) = try? await URLSession.shared.data(for: request),
                  let finalURL = response.url?.absoluteString else { return false }
            return !finalURL.contains("/login")
        }

        deinit { timer?.invalidate() }
    }
}
