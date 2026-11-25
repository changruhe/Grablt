import Foundation

enum KuaishouService {
    static let mobileUA =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 27_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/27.0 Mobile/15E148 Safari/604.1"
    static let referer = "https://www.kuaishou.com/"

    static func extract(url: String, loginCookies: String? = nil) async throws -> ExtractionResult {
        var request = URLRequest(url: URL(string: url)!, timeoutInterval: 20)
        request.setValue(mobileUA, forHTTPHeaderField: "User-Agent")
        if let loginCookies {
            request.setValue(loginCookies, forHTTPHeaderField: "Cookie")
        }
        let (data, _) = try await URLSession.shared.data(for: request)
        guard let html = String(data: data, encoding: .utf8),
              html.contains("INIT_STATE") else {
            throw GrabError.badResponse("快手页面数据被拦截，换个链接试试")
        }
        guard let photo = parsePhoto(html: html) else {
            throw GrabError.badResponse("快手数据解析失败（可能需要登录或链接失效）")
        }
        return buildResult(photo: photo, link: url)
    }

    static func parsePhoto(html: String) -> [String: Any]? {
        guard let start = html.range(of: "window.INIT_STATE = "),
              let end = html.range(of: "</script>", range: start.upperBound..<html.endIndex) else {
            return nil
        }
        var raw = String(html[start.upperBound..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.hasSuffix(";") { raw.removeLast() }
        guard let obj = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] else {
            return nil
        }
        return findPhoto(obj, depth: 0)
    }

    private static func findPhoto(_ node: Any, depth: Int) -> [String: Any]? {
        if depth > 8 { return nil }
        if let dict = node as? [String: Any] {
            if dict["photoId"] != nil,
               dict["manifest"] != nil || dict["mainMvUrls"] != nil || dict["photoUrl"] != nil {
                return dict
            }
            for value in dict.values {
                if let hit = findPhoto(value, depth: depth + 1) { return hit }
            }
        } else if let arr = node as? [[String: Any]] {
            for value in arr {
                if let hit = findPhoto(value, depth: depth + 1) { return hit }
            }
        }
        return nil
    }

    static func buildResult(photo: [String: Any], link: String) -> ExtractionResult {
        let caption = photo["caption"] as? String ?? ""
        let title = caption.isEmpty ? "快手作品" : String(caption.prefix(40))
        let author = photo["userName"] as? String
        let cover = ((photo["coverUrls"] as? [[String: Any]])?.first)?["url"] as? String
        var items: [MediaItem] = []
        let width = photo["width"] as? Int
        let height = photo["height"] as? Int

        var candidates: [String] = []
        if let manifest = photo["manifest"] as? [String: Any],
           let adaptationSets = manifest["adaptationSet"] as? [[String: Any]] {
            var reps: [(w: Int, h: Int, urls: [String])] = []
            for set in adaptationSets {
                for rep in set["representation"] as? [[String: Any]] ?? [] {
                    var urls: [String] = []
                    if let url = rep["url"] as? String, !url.isEmpty { urls.append(url) }
                    urls += rep["backupUrl"] as? [String] ?? []
                    if !urls.isEmpty {
                        reps.append((rep["width"] as? Int ?? 0, rep["height"] as? Int ?? 0, urls))
                    }
                }
            }
            for rep in reps.sorted(by: { $0.h > $1.h }) {
                candidates += rep.urls
            }
        }
        for mv in photo["mainMvUrls"] as? [[String: Any]] ?? [] {
            if let url = mv["url"] as? String { candidates.append(url) }
        }
        var seen = Set<String>()
        candidates = candidates.filter { seen.insert($0).inserted }
        if !candidates.isEmpty {
            items.append(MediaItem(
                kind: .video,
                previewURL: cover,
                videoURLs: candidates,
                width: width,
                height: height,
                referer: referer
            ))
        }

        if items.isEmpty, let photoUrl = photo["photoUrl"] as? String, !photoUrl.isEmpty {
            items.append(MediaItem(
                kind: .image,
                previewURL: photoUrl,
                imageURL: photoUrl,
                videoURLs: [],
                width: width,
                height: height,
                referer: referer
            ))
        }

        return ExtractionResult(
            platform: .kuaishou,
            title: title,
            author: author,
            coverURL: cover,
            items: items,
            link: link
        )
    }
}
