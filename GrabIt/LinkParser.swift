import Foundation

enum LinkParser {
    private static let patterns: [(Platform, NSRegularExpression)] = {
        let defs: [(Platform, String)] = [
            (.xiaohongshu, #"https?://[^\s"'<>]*xhslink\.(?:cn|com)/[^\s"'<>]+"#),
            (.xiaohongshu, #"https?://[^\s"'<>]*xiaohongshu\.com/[^\s"'<>]+"#),
            (.douyin, #"https?://[^\s"'<>]*v\.douyin\.com/[^\s"'<>]+"#),
            (.douyin, #"https?://[^\s"'<>]*iesdouyin\.com/[^\s"'<>]+"#),
            (.douyin, #"https?://[^\s"'<>]*douyin\.com/[^\s"'<>]+"#),
            (.weibo, #"https?://[^\s"'<>]*t\.cn/[^\s"'<>]+"#),
            (.weibo, #"https?://[^\s"'<>]*m\.weibo\.cn/[^\s"'<>]+"#),
            (.weibo, #"https?://[^\s"'<>]*weibo\.com/[^\s"'<>]+"#),
            (.weibo, #"https?://[^\s"'<>]*weibo\.cn/[^\s"'<>]+"#),
            (.kuaishou, #"https?://[^\s"'<>]*v\.kuaishou\.com/[^\s"'<>]+"#),
            (.kuaishou, #"https?://[^\s"'<>]*kuaishou\.com/[^\s"'<>]+"#),
            (.kuaishou, #"https?://[^\s"'<>]*chenzhongtech\.com/[^\s"'<>]+"#),
            (.kuaishou, #"https?://[^\s"'<>]*ksapisrv\.com/[^\s"'<>]+"#),
        ]
        return defs.map { platform, pattern in
            (platform, try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive]))
        }
    }()

    static func parse(_ text: String) -> (url: String, platform: Platform)? {
        for (platform, regex) in patterns {
            if let m = regex.firstMatch(in: text, options: [], range: NSRange(text.startIndex..., in: text)),
               let range = Range(m.range, in: text) {
                var url = String(text[range])
                while let last = url.last, ".,!?】」）)\"'；;".contains(last) {
                    url.removeLast()
                }
                return (url, platform)
            }
        }
        return nil
    }
}
