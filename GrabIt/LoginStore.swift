import Foundation

/** 小红书登录 Cookie 存储（用于下载时携带登录态获取无水印原图） */
final class LoginStore {
    static let shared = LoginStore()
    private let defaults = UserDefaults.standard

    func cookies(for platform: Platform) -> String? {
        defaults.string(forKey: "grabit.login.cookie.\(platform.rawValue)")
    }

    func save(_ platform: Platform, cookies: String) {
        defaults.set(cookies, forKey: "grabit.login.cookie.\(platform.rawValue)")
    }

    func logout(_ platform: Platform) {
        defaults.removeObject(forKey: "grabit.login.cookie.\(platform.rawValue)")
    }
}
