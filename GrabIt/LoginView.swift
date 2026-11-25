import SwiftUI
import WebKit

struct LoginPlatformConfig {
    let platform: Platform
    let loginURL: String
    let siteURL: String
    let domain: String
    let markers: [String]
    let brandColorHex: String

    static let all: [LoginPlatformConfig] = [
        LoginPlatformConfig(
            platform: .xiaohongshu,
            loginURL: "https://www.xiaohongshu.com/login",
            siteURL: "https://www.xiaohongshu.com/",
            domain: "xiaohongshu.com",
            markers: ["web_session"],
            brandColorHex: "FF2442"
        ),
    ]
}

final class LoginStore: ObservableObject {
    static let shared = LoginStore()
    @Published private(set) var loggedIn: Set<Platform> = []

    private let defaults = UserDefaults.standard

    private init() {
        for config in LoginPlatformConfig.all where cookies(for: config.platform) != nil {
            loggedIn.insert(config.platform)
        }
    }

    func cookies(for platform: Platform) -> String? {
        defaults.string(forKey: "grabit.login.cookie.\(platform.rawValue)")
    }

    func config(for platform: Platform) -> LoginPlatformConfig? {
        LoginPlatformConfig.all.first { $0.platform == platform }
    }

    func save(_ platform: Platform, cookies: String) {
        defaults.set(cookies, forKey: "grabit.login.cookie.\(platform.rawValue)")
        loggedIn.insert(platform)
    }

    func logoutAsync(_ platform: Platform) async {
        await MainActor.run { logout(platform) }
    }

    func logout(_ platform: Platform) {
        defaults.removeObject(forKey: "grabit.login.cookie.\(platform.rawValue)")
        loggedIn.remove(platform)
        WKWebsiteDataStore.default().fetchDataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()) { records in
            let domain = LoginPlatformConfig.all.first { $0.platform == platform }?.domain ?? ""
            let hits = records.filter { $0.displayName.contains(domain) }
            if !hits.isEmpty {
                WKWebsiteDataStore.default().removeData(
                    ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                    for: hits,
                    completionHandler: {}
                )
            }
        }
    }
}

struct LoginView: View {
    @ObservedObject private var store = LoginStore.shared
    @State private var activeConfig: LoginPlatformConfig?

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                Text("登录小红书后可获取无水印原图")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                ForEach(LoginPlatformConfig.all, id: \.platform) { config in
                    loginRow(config)
                }
                Spacer()
            }
            .padding(20)
            .navigationTitle("登录")
            .sheet(item: $activeConfig) { config in
                LoginWebSheet(config: config)
            }
        }
    }

    private func loginRow(_ config: LoginPlatformConfig) -> some View {
        let isLoggedIn = store.loggedIn.contains(config.platform)
        return HStack(spacing: 12) {
            Button {
                activeConfig = config
            } label: {
                HStack {
                    Text(isLoggedIn ? "已登录" : "登录\(config.platform.rawValue)")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .padding(.vertical, 14)
                .background(
                    isLoggedIn
                        ? Color(uiColor: .systemGray4)
                        : Color(hex: config.brandColorHex)
                )
                .foregroundStyle(isLoggedIn ? Color.secondary : Color.white)
                .clipShape(.rect(cornerRadius: 14))
            }
            .disabled(isLoggedIn)

            if isLoggedIn {
                Button {
                    store.logout(config.platform)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
            }
        }
    }
}

extension LoginPlatformConfig: Identifiable {
    var id: String { platform.rawValue }
}

struct LoginWebSheet: View {
    let config: LoginPlatformConfig
    @Environment(\.dismiss) private var dismiss
    @State private var hint = "建议切换到短信验证码登录（扫码需用另一台设备）；登录成功后自动返回"

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                LoginWebView(config: config) { cookieHeader in
                    LoginStore.shared.save(config.platform, cookies: cookieHeader)
                    dismiss()
                }
                .ignoresSafeArea(edges: .bottom)
                Text(hint)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(10)
            }
            .navigationTitle("登录\(config.platform.rawValue)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

struct LoginWebView: UIViewRepresentable {
    let config: LoginPlatformConfig
    let onDetected: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(config: config, onDetected: onDetected)
    }

    func makeUIView(context: Context) -> WKWebView {
        let wv = WKWebView(frame: .zero, configuration: context.coordinator.webConfig)
        wv.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
        context.coordinator.webView = wv
        wv.load(URLRequest(url: URL(string: config.loginURL)!))
        context.coordinator.startPolling()
        return wv
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator {
        let config: LoginPlatformConfig
        let onDetected: (String) -> Void
        var timer: Timer?
        weak var webView: WKWebView?

        init(config: LoginPlatformConfig, onDetected: @escaping (String) -> Void) {
            self.config = config
            self.onDetected = onDetected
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

        private var lastSessionValue: String?
        private var validating = false

        private func poll() {
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { [weak self] cookies in
                guard let self else { return }
                let domainCookies = cookies.filter { $0.domain.contains(self.config.domain) }
                let sessionCookie = domainCookies.first { $0.name == "web_session" }
                guard let sessionCookie, sessionCookie.value != self.lastSessionValue, !self.validating else { return }
                self.lastSessionValue = sessionCookie.value
                self.validating = true
                let header = domainCookies
                    .map { "\($0.name)=\($0.value)" }
                    .joined(separator: "; ")
                Task { [weak self] in
                    // web_session 出现/变化不代表真登录（访客态也会种），请求桌面版页面验证
                    let verified = await Self.verifyLogin(cookies: header)
                    self?.validating = false
                    if verified {
                        DispatchQueue.main.async {
                            self?.timer?.invalidate()
                            self?.onDetected(header)
                        }
                    }
                }
            }
        }

        /// 用当前 Cookie 请求桌面版首页：未登录会 302 到 /login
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
