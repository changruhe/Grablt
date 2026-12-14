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
    @State private var showChangelog = false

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
            .onAppear {
                if ProcessInfo.processInfo.environment["GRABIT_OPEN_LOGIN"] != nil { showLogin = true }
            }
            .sheet(isPresented: $showLogin) {
                LoginSheet()
            }
            .sheet(isPresented: $showChangelog) {
                ChangelogView()
            }
            .overlay(alignment: .bottom) {
                HStack(spacing: 12) {
                    Text("当前版本：V\(Self.appVersion)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button {
                        hapticTap(.light)
                        showChangelog = true
                    } label: {
                        Text("更新日志")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.bottom, 16)
            }
        }
    }

    private static var appVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? ""
    }
}

/// 更新日志（新版本在前）
enum Changelog {
    struct Entry {
        let version: String
        let notes: [String]
    }

    static let entries: [Entry] = [
        Entry(version: "1.1.4", notes: [
            "修复小红书 xhslink.com 短链接无法识别的问题",
        ]),
        Entry(version: "1.1.3", notes: [
            "修复 HDR 笔记下载后相册不显示 HDR 效果",
            "HDR 强度调整为适中（3.5）",
        ]),
        Entry(version: "1.1.2", notes: [
            "小红书实况照片兼容 OPPO 相册识别",
            "修复抖音图文链接无法解析作品 ID",
            "抖音图集支持 Live Photo 实况下载",
        ]),
        Entry(version: "1.1.1", notes: [
            "登录页新增二维码截图提示",
            "修复 HDR 实况照片解析闪退",
            "实况照片封面改用笔记原图，更清晰",
        ]),
        Entry(version: "1.1.0", notes: [
            "底部导航改为「取片 / 设置」，登录移入设置页",
            "修复结果卡封面图缺失",
            "修复小红书部分笔记请求被风控",
        ]),
        Entry(version: "1.0.7", notes: [
            "小红书改用桌面版图源，图片无水印全分辨率",
            "全部按钮支持马达震动反馈",
        ]),
        Entry(version: "1.0.6", notes: [
            "结果列表显示实际下载分辨率",
        ]),
        Entry(version: "1.0.5", notes: [
            "修复小红书图片下载为 240×320 占位小图",
        ]),
        Entry(version: "1.0.4", notes: [
            "新增快手视频 / 图片下载",
        ]),
        Entry(version: "1.0.3", notes: [
            "支持微博短视频（fid 链接）解析",
        ]),
        Entry(version: "1.0.2", notes: [
            "解析稳定性与兼容性修复",
        ]),
        Entry(version: "1.0.1", notes: [
            "稳定性修复",
        ]),
        Entry(version: "1.0.0", notes: [
            "首个版本：小红书 / 抖音 / 微博 视频与图片下载",
        ]),
    ]
}

/// 更新日志弹窗
struct ChangelogView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(Changelog.entries, id: \.version) { entry in
                    Section("V\(entry.version)") {
                        ForEach(entry.notes, id: \.self) { note in
                            HStack(alignment: .top, spacing: 8) {
                                Text("·")
                                    .foregroundStyle(.secondary)
                                Text(note)
                                    .font(.subheadline)
                            }
                        }
                    }
                }
            }
            .navigationTitle("更新日志")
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
        .presentationDetents([.medium, .large])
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
