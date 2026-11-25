import Foundation

enum WeiboService {
    static let mobileUA =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 27_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/27.0 Mobile/15E148 Safari/604.1"
    static let referer = "https://m.weibo.cn/"
    static let desktopUA =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    private static let fidRegex = try! NSRegularExpression(pattern: #"(?:fid=|/tv/show/)(\d+:\d+)"#)

    static func extract(url: String, loginCookies: String? = nil) async throws -> ExtractionResult {
        // 微博短视频：video.weibo.com/show?fid=xxx 或 weibo.com/tv/show/xxx
        if let fid = fidRegex.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)),
           let r = Range(fid.range(at: 1), in: url) {
            return try await extractVideoShow(url: url, fid: String(url[r]), loginCookies: loginCookies)
        }
        let bid = try await resolveBid(url: url)
        let cookies: String
        if let loginCookies {
            cookies = loginCookies
        } else {
            cookies = try await visitorCookies()
        }
        var request = URLRequest(url: URL(string: "https://m.weibo.cn/statuses/show?id=\(bid)")!, timeoutInterval: 20)
        request.setValue(mobileUA, forHTTPHeaderField: "User-Agent")
        request.setValue(referer, forHTTPHeaderField: "Referer")
        request.setValue(cookies, forHTTPHeaderField: "Cookie")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw GrabError.badResponse("微博接口返回异常")
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (obj["ok"] as? Int) == 1,
              let statusObj = digStatus(obj) else {
            throw GrabError.badResponse("微博内容获取失败（可能需要登录或链接失效）")
        }
        return buildResult(status: statusObj, link: url)
    }

    /// 微博短视频：PC 组件接口 Component_Play_Playinfo（oid=fid），urls 含全部清晰度
    static func extractVideoShow(url link: String, fid: String, loginCookies: String? = nil) async throws -> ExtractionResult {
        let cookies: String
        if let loginCookies {
            cookies = loginCookies
        } else {
            cookies = try await visitorCookies()
        }
        let page = ("/tv/show/\(fid)" as NSString)
            .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "/tv/show/\(fid)"
        let jsonBody = #"{"Component_Play_Playinfo":{"oid":"\#(fid)"}}"#
        var request = URLRequest(
            url: URL(string: "https://weibo.com/tv/api/component?page=\(page)")!,
            timeoutInterval: 20
        )
        request.httpMethod = "POST"
        request.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
        request.setValue("https://weibo.com/tv/show/\(fid)", forHTTPHeaderField: "Referer")
        request.setValue(cookies, forHTTPHeaderField: "Cookie")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = ("data=" + (jsonBody as NSString).addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!)
            .data(using: .utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw GrabError.badResponse("微博视频接口返回异常")
        }
        guard let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw GrabError.badResponse("微博视频接口返回异常")
        }
        let obj = parsed
        guard obj["code"] as? String == "100000",
              let info = dig(obj, "data", "Component_Play_Playinfo") as? [String: Any] else {
            let msg = (obj["msg"] as? String) ?? "未知错误"
            throw GrabError.badResponse("微博视频获取失败（\(msg)）")
        }
        guard let urls = info["urls"] as? [String: String] else {
            throw GrabError.badResponse("微博视频地址缺失")
        }
        let templateRegex = try! NSRegularExpression(pattern: #"(\d{3,4})x(\d{3,4})"#)
        var ranked: [(rank: Int, url: String, w: Int, h: Int)] = []
        for (_, rawURL) in urls {
            var u = rawURL
            if u.hasPrefix("//") { u = "https:" + u }
            var w = 0, h = 0
            if let m = templateRegex.firstMatch(in: u, range: NSRange(u.startIndex..., in: u)),
               let rw = Range(m.range(at: 1), in: u), let rh = Range(m.range(at: 2), in: u),
               let wv = Int(u[rw]), let hv = Int(u[rh]) {
                w = wv
                h = hv
            }
            ranked.append((max(w, h), u, w, h))
        }
        guard !ranked.isEmpty else { throw GrabError.badResponse("微博视频地址缺失") }
        ranked.sort { $0.rank > $1.rank }
        let best = ranked[0]
        let author = info["author"] as? String ?? info["nickname"] as? String
        var cover = info["cover_image"] as? String
        if let c = cover, c.hasPrefix("//") { cover = "https:" + c }
        let title = (info["title"] as? String) ?? (author.map { "\($0) 的微博视频" } ?? "微博视频")
        return ExtractionResult(
            platform: .weibo,
            title: String(title.prefix(40)),
            author: author,
            coverURL: cover,
            items: [
                MediaItem(
                    kind: .video,
                    previewURL: cover,
                    videoURLs: ranked.map(\.url),
                    width: best.w > 0 ? best.w : nil,
                    height: best.h > 0 ? best.h : nil,
                    referer: referer
                )
            ],
            link: link
        )
    }

    static func digStatus(_ obj: [String: Any]) -> [String: Any]? {
        if let d = obj["data"] as? [String: Any] {
            if let s = d["data"] as? [String: Any] { return s }
            if d.keys.contains(where: { $0 == "text" || $0 == "pics" || $0 == "page_info" }) { return d }
        }
        return nil
    }

    static func resolveBid(url: String) async throws -> String {
        let patterns = [
            #"/status(?:es)?/([0-9A-Za-z]+)"#,
            #"/detail/([0-9A-Za-z]+)"#,
            #"weibo\.com/[0-9]+/([0-9A-Za-z]+)"#,
        ]
        for p in patterns {
            if let bid = capture(p, in: url) { return bid }
        }
        var request = URLRequest(url: URL(string: url)!, timeoutInterval: 20)
        request.setValue(mobileUA, forHTTPHeaderField: "User-Agent")
        let (_, response) = try await URLSession.shared.data(for: request)
        if let finalURL = response.url?.absoluteString {
            for p in patterns {
                if let bid = capture(p, in: finalURL) { return bid }
            }
        }
        throw GrabError.badResponse("无法从链接解析微博内容 ID")
    }

    private static func capture(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let m = regex.firstMatch(in: text, options: [], range: NSRange(text.startIndex..., in: text)),
              m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[r])
    }

    static func visitorCookies() async throws -> String {
        var request = URLRequest(url: URL(string: "https://passport.weibo.com/visitor/genvisitor")!, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue(mobileUA, forHTTPHeaderField: "User-Agent")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let payload = "c=android+3&gc=&cb=gen_callback&fp=%7B%7D"
        request.httpBody = payload.data(using: .utf8)
        let (data1, _) = try await URLSession.shared.data(for: request)
        guard let s1 = String(data: data1, encoding: .utf8),
              let tid = capture(#""tid":"([^"]+)""#, in: s1) else {
            throw GrabError.badResponse("微博访客授权失败")
        }
        var request2 = URLRequest(
            url: URL(string: "https://passport.weibo.com/visitor/visitor?a=incarnate&t=\(tid)&w=2&c=095&gc=&cb=cross_domain&from=weibo&_rand=0.42")!,
            timeoutInterval: 20
        )
        request2.setValue(mobileUA, forHTTPHeaderField: "User-Agent")
        let (data2, _) = try await URLSession.shared.data(for: request2)
        guard let s2 = String(data: data2, encoding: .utf8) else {
            throw GrabError.badResponse("微博访客授权失败")
        }
        let sub = capture(#""sub":"([^"]+)""#, in: s2)
        let subp = capture(#""subp":"([^"]+)""#, in: s2)
        guard let sub else {
            throw GrabError.badResponse("微博访客授权失败")
        }
        return "SUB=\(sub); SUBP=\(subp ?? ""); mweibo_bff=1"
    }

    static func buildResult(status: [String: Any], link: String) -> ExtractionResult {
        let rawText = (status["text"] as? String) ?? ""
        let title = stripHTML(rawText).trimmingCharacters(in: .whitespacesAndNewlines)
        let author = dig(status, "user", "screen_name") as? String
        let pics = status["pics"] as? [[String: Any]] ?? []
        let pageInfo = status["page_info"] as? [String: Any] ?? [:]
        var items: [MediaItem] = []

        if let mediaInfo = pageInfo["media_info"] as? [String: Any],
           mediaInfo["stream_url"] != nil || mediaInfo["stream_url_hd"] != nil || mediaInfo["playback_list"] != nil {
            var candidates: [String] = []
            if let list = mediaInfo["playback_list"] as? [[String: Any]] {
                let labeled: [(Int, String)] = list.compactMap { entry in
                    guard let playInfo = entry["play_info"] as? [String: Any],
                          let url = playInfo["url"] as? String else { return nil }
                    let label = (playInfo["label"] as? String) ?? ""
                    let rank = label.contains("1080") ? 4 : label.contains("720") ? 3 : label.contains("hd") ? 2 : 1
                    return (rank, url)
                }
                candidates = labeled.sorted { $0.0 > $1.0 }.map(\.1)
            }
            if let hd = mediaInfo["stream_url_hd"] as? String, !hd.isEmpty { candidates.append(hd) }
            if let sd = mediaInfo["stream_url"] as? String, !sd.isEmpty { candidates.append(sd) }
            if !candidates.isEmpty {
                let cover = dig(pageInfo, "page_pic", "url") as? String
                items.append(MediaItem(
                    kind: .video,
                    previewURL: cover,
                    videoURLs: candidates,
                    referer: referer
                ))
            }
        }

        if items.isEmpty {
            for pic in pics {
                let large = pic["large"] as? [String: Any]
                let imageURL = (large?["url"] as? String) ?? ((pic["url"] as? String))
                guard let imageURL else { continue }
                var liveURLs: [String] = []
                if let video = pic["video"] as? [String: Any] {
                    if let url = video["url"] as? String, !url.isEmpty { liveURLs = [url] }
                    if let pi = video["play_info"] as? [String: Any],
                       let url = pi["url"] as? String, !url.isEmpty { liveURLs = [url] }
                }
                items.append(MediaItem(
                    kind: liveURLs.isEmpty ? .image : .livePhoto,
                    previewURL: imageURL,
                    imageURL: imageURL,
                    videoURLs: liveURLs,
                    referer: referer
                ))
            }
        }

        return ExtractionResult(
            platform: .weibo,
            title: title.isEmpty ? "微博内容" : String(title.prefix(40)),
            author: author,
            coverURL: items.first?.previewURL,
            items: items,
            link: link
        )
    }

    private static func dig(_ json: [String: Any], _ path: String...) -> Any? {
        var current: Any = json
        for key in path {
            guard let dict = current as? [String: Any], let next = dict[key] else { return nil }
            current = next
        }
        return current
    }

    static func stripHTML(_ html: String) -> String {
        html.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
    }
}
