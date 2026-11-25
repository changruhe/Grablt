import Foundation

enum XhsService {
    static let mobileUA =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 27_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/27.0 Mobile/15E148 Safari/604.1"

    static let desktopUA =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    static func extract(url: String, loginCookies: String? = nil) async throws -> ExtractionResult {
        var request = URLRequest(url: URL(string: url)!, timeoutInterval: 20)
        request.setValue(mobileUA, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let finalURL = response.url?.absoluteString,
              let html = String(data: data, encoding: .utf8) else {
            throw GrabError.badResponse("小红书链接打开失败")
        }
        // 登录态：尝试桌面版页面（可解析无水印原图），失败自动回退移动版
        if let loginCookies,
           let noteId = extractNoteId(from: finalURL) ?? nil,
           let tokenRange = finalURL.range(of: "xsec_token=[^&]+", options: .regularExpression) {
            let token = String(finalURL[tokenRange])
            if let desktop = try? await fetchDesktopNote(noteId: noteId, token: token, cookies: loginCookies) {
                return desktop
            }
        }
        guard html.contains("__INITIAL_STATE__") else {
            throw GrabError.badResponse("小红书页面数据被拦截，换个链接试试")
        }
        let noteId = extractNoteId(from: finalURL) ?? ""
        guard let json = parseState(html) else {
            throw GrabError.badResponse("小红书数据解析失败")
        }
        let note = locateNote(json: json, noteId: noteId)
        guard let note else { throw GrabError.badResponse("未能读取笔记内容（可能需要登录或链接失效）") }
        return buildResult(note: note, link: url)
    }

    static func extractNoteId(from url: String) -> String? {
        guard let m = range(of: #"/(?:explore|discovery/item|item)/([0-9a-f]{24})"#, in: url) else { return nil }
        return m
    }

    private static func range(of pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let m = regex.firstMatch(in: text, options: [], range: NSRange(text.startIndex..., in: text)),
              m.numberOfRanges > 1,
              let r = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[r])
    }

    static func parseState(_ html: String) -> [String: Any]? {
        guard let start = html.range(of: "window.__INITIAL_STATE__=") else { return nil }
        let rest = html[start.upperBound...]
        guard let end = rest.range(of: "</script>") else { return nil }
        var raw = String(rest[..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.hasSuffix(";") { raw.removeLast() }
        for attempt in [raw, raw.replacingOccurrences(of: "undefined", with: "null")] {
            if let data = attempt.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                return obj
            }
        }
        return nil
    }

    /// 桌面版 explore 页（需登录 Cookie），SSR 内嵌 noteDetailMap，图片为无水印的 WB 场景
    static func fetchDesktopNote(noteId: String, token: String, cookies: String) async throws -> ExtractionResult? {
        let urlString = "https://www.xiaohongshu.com/explore/\(noteId)?\(token)&xsec_source=app_share"
        var request = URLRequest(url: URL(string: urlString)!, timeoutInterval: 20)
        request.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
        request.setValue(cookies, forHTTPHeaderField: "Cookie")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let html = String(data: data, encoding: .utf8),
              let finalURL = response.url?.absoluteString else { return nil }
        if finalURL.contains("/login") {
            // Cookie 已失效（访客态被误存为登录态），自动清除
            await LoginStore.shared.logoutAsync(.xiaohongshu)
            return nil
        }
        guard html.contains("noteDetailMap") else { return nil }
        guard let json = parseState(html),
              let note = locateNote(json: json, noteId: noteId) else { return nil }
        return buildResult(note: note, link: urlString)
    }

    static func locateNote(json: [String: Any], noteId: String) -> [String: Any]? {
        if let noteData = dig(json, "noteData", "data", "noteData") as? [String: Any],
           noteData.keys.contains(where: { $0 == "noteId" || $0 == "imageList" || $0 == "video" }) {
            return noteData
        }
        if let noteData = dig(json, "noteData", "data") as? [String: Any],
           let inner = noteData["noteData"] as? [String: Any] {
            return inner
        }
        if let detailMap = dig(json, "note", "noteDetailMap") as? [String: Any] {
            if let hit = (noteId.isEmpty ? nil : detailMap[noteId]) as? [String: Any],
               let note = hit["note"] as? [String: Any] {
                return note
            }
            if let first = detailMap.values.compactMap({ ($0 as? [String: Any])?["note"] as? [String: Any] }).first {
                return first
            }
        }
        return nil
    }

    private static func dig(_ json: [String: Any], _ path: String...) -> Any? {
        var current: Any = json
        for key in path {
            guard let dict = current as? [String: Any], let next = dict[key] else { return nil }
            current = next
        }
        return current
    }

    static func buildResult(note: [String: Any], link: String) -> ExtractionResult {
        let title = (note["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? ((note["desc"] as? String) ?? "").prefix(30).description
        let author = dig(note, "user", "nickname") as? String
            ?? dig(note, "user", "nickName") as? String
        let cover = (note["cover"] as? [String: Any])?["url"] as? String
            ?? ((note["imageList"] as? [[String: Any]])?.first)?["url"] as? String
        var items: [MediaItem] = []
        let type = note["type"] as? String ?? ""

        if type == "video", let video = note["video"] as? [String: Any] {
            let media = (video["media"] as? [String: Any]) ?? (video["mediaV2"] as? [String: Any]) ?? video
            if let stream = media["stream"] as? [String: Any] {
                var candidates: [(w: Int, h: Int, bitrate: Int, isH264: Bool, isWeb: Bool, url: String, backups: [String])] = []
                for (codec, value) in stream {
                    guard let arr = value as? [[String: Any]] else { continue }
                    for v in arr {
                        let url = v["masterUrl"] as? String ?? v["master_url"] as? String
                        guard let url, !url.isEmpty else { continue }
                        let h = (v["height"] as? Int) ?? (v["masterHeight"] as? Int) ?? 0
                        let w = (v["width"] as? Int) ?? (v["masterWidth"] as? Int) ?? 0
                        let br = (v["avgBitrate"] as? Int) ?? (v["avg_bitrate"] as? Int) ?? 0
                        let desc = (v["streamDesc"] as? String) ?? (v["stream_desc"] as? String) ?? ""
                        let isWeb = desc.uppercased().contains("WEB")
                        candidates.append((w, h, br, codec == "h264", isWeb, url, v["backupUrls"] as? [String] ?? []))
                    }
                }
                // 网页流(MP4_WEB)无水印，优先；同级取更高分辨率，再优先 h264
                if let best = candidates.sorted(by: { lhs, rhs in
                    if lhs.isWeb != rhs.isWeb { return lhs.isWeb }
                    if lhs.h != rhs.h { return lhs.h > rhs.h }
                    if lhs.isH264 != rhs.isH264 { return lhs.isH264 }
                    return lhs.bitrate > rhs.bitrate
                }).first {
                    let coverImg = (video["image"] as? [String: Any])
                    items.append(MediaItem(
                        kind: .video,
                        previewURL: pickImageURL(coverImg) ?? cover,
                        videoURLs: [best.url] + best.backups,
                        width: best.w,
                        height: best.h,
                        referer: "https://www.xiaohongshu.com/"
                    ))
                }
            }
        }

        if items.isEmpty, let imageList = (note["imageList"] as? [[String: Any]])
            ?? (note["image_list"] as? [[String: Any]]) {
            for img in imageList {
                let live = (img["livePhoto"] as? Bool) ?? (img["live_photo"] as? Bool) ?? false
                var streamVideoURLs: [String] = []
                if live, let stream = img["stream"] as? [String: Any] {
                    var lc: [(h: Int, isH264: Bool, url: String)] = []
                    for (codec, value) in stream {
                        guard let arr = value as? [[String: Any]] else { continue }
                        for v in arr {
                            if let url = v["masterUrl"] as? String ?? v["master_url"] as? String, !url.isEmpty {
                                lc.append(((v["height"] as? Int) ?? 0, codec == "h264", url))
                            }
                        }
                    }
                    streamVideoURLs = lc.sorted { lhs, rhs in
                        lhs.h != rhs.h ? lhs.h > rhs.h : lhs.isH264 && !rhs.isH264
                    }.map(\.url)
                }
                let item = MediaItem(
                    kind: live && !streamVideoURLs.isEmpty ? .livePhoto : .image,
                    previewURL: pickImageURL(img),
                    imageURL: pickImageURL(img),
                    videoURLs: streamVideoURLs,
                    width: img["width"] as? Int,
                    height: img["height"] as? Int,
                    referer: "https://www.xiaohongshu.com/"
                )
                items.append(item)
            }
        }

        return ExtractionResult(
            platform: .xiaohongshu,
            title: title,
            author: author,
            coverURL: cover,
            items: items,
            link: link
        )
    }

    static func pickImageURL(_ dict: [String: Any]?) -> String? {
        guard let dict else { return nil }
        // H5_PRV 是 240x320 占位图，必须优先取详情场景（1080px）与 url 字段
        if let infoList = dict["infoList"] as? [[String: Any]] ?? dict["info_list"] as? [[String: Any]] {
            let detailScenes = ["H5_DTL", "WB_DFT", "WB_DTL"]
            for scene in detailScenes {
                if let hit = infoList.first(where: {
                    ($0["imageScene"] as? String ?? $0["image_scene"] as? String) == scene
                }), let url = hit["url"] as? String, !url.isEmpty {
                    return url
                }
            }
            if let url = (infoList.last)?["url"] as? String, !url.isEmpty { return url }
        }
        return dict["url"] as? String ?? dict["urlDefault"] as? String ?? dict["url_default"] as? String
    }
}

enum GrabError: LocalizedError {
    case badResponse(String)
    var errorDescription: String? {
        switch self {
        case .badResponse(let msg): return msg
        }
    }
}
