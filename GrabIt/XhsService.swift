import Foundation

enum XhsService {
    static let mobileUA =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 27_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/27.0 Mobile/15E148 Safari/604.1"
    static let desktopUA =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    static func extract(url: String, loginCookies: String? = nil) async throws -> ExtractionResult {
        var request = URLRequest(url: URL(string: url)!, timeoutInterval: 20)
        request.setValue(mobileUA, forHTTPHeaderField: "User-Agent")
        // 与安卓 OkHttp 行为对齐：不自动携带系统 cookie 存储里的历史 cookie，只发显式设置的头
        request.httpShouldHandleCookies = false
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let finalURL = response.url?.absoluteString,
              let html = String(data: data, encoding: .utf8) else {
            throw GrabError.badResponse("小红书链接打开失败")
        }
        // 优先走桌面版页面：WB_DFT 场景是无水印全分辨率图（移动版只有带水印的 h5_1080jpg）
        let noteId = extractNoteId(from: finalURL) ?? ""
        if let tokenRange = finalURL.range(of: "xsec_token=[^&]+", options: .regularExpression) {
            let token = String(finalURL[tokenRange])
            var attempts: [String?] = [nil]
            if let loginCookies { attempts.append(loginCookies) }
            for cookie in attempts {
                if let desktop = try? await fetchDesktopNote(noteId: noteId, token: token, cookie: cookie) {
                    return desktop
                }
            }
        }
        guard html.contains("__INITIAL_STATE__") else {
            throw GrabError.badResponse("小红书页面数据被拦截，换个链接试试")
        }
        guard let json = parseState(html) else {
            throw GrabError.badResponse("小红书数据解析失败")
        }
        let note = locateNote(json: json, noteId: noteId)
        guard let note else { throw GrabError.badResponse("未能读取笔记内容（可能需要登录或链接失效）") }
        return buildResult(note: note, link: url)
    }

    /// 桌面版 explore 页：noteDetailMap 内嵌 WB_DFT（无水印全分辩率）。部分笔记需登录 Cookie
    static func fetchDesktopNote(noteId: String, token: String, cookie: String?) async throws -> ExtractionResult? {
        let urlString = "https://www.xiaohongshu.com/explore/\(noteId)?\(token)&xsec_source=pc_feed"
        var request = URLRequest(url: URL(string: urlString)!, timeoutInterval: 20)
        request.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
        // 风控按请求头判定：缺 Accept 会被 302 到登录页，导致回退移动版拿到带水印图
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,image/apng,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
        // 与安卓 OkHttp 行为对齐：不自动携带系统 cookie 存储里的历史 cookie（设备风控可能按旧 cookie 拉黑），只发显式设置的头
        request.httpShouldHandleCookies = false
        if let cookie { request.setValue(cookie, forHTTPHeaderField: "Cookie") }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let html = String(data: data, encoding: .utf8),
              let finalURL = response.url?.absoluteString,
              !finalURL.contains("/login"),
              html.contains("noteDetailMap") else { return nil }
        guard let json = parseState(html),
              let note = locateNote(json: json, noteId: noteId) else { return nil }
        return buildResult(note: note, link: urlString)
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
        // 桌面页可能内嵌 JS 表达式 new Set([])（noteFeedback.pendingNoteIds），JSON 解析会直接失败，
        // 失败即回退移动版拿到带水印图，必须先归一化为数组
        let noUndefined = raw.replacingOccurrences(of: "undefined", with: "null")
        let noSet = noUndefined.replacingOccurrences(of: #"new Set\((\[[^\]]*\])\)"#, with: "$1", options: .regularExpression)
        for attempt in [raw, noUndefined, noSet] {
            if let data = attempt.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                return obj
            }
        }
        return nil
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

    /** 实况视频流带 hdrType>0 即为 HDR 实况 */
    private static func hasHdrStream(_ img: [String: Any]) -> Bool {
        guard let stream = img["stream"] as? [String: Any] else { return false }
        for (_, value) in stream {
            guard let arr = value as? [[String: Any]] else { continue }
            for v in arr {
                if let t = v["hdrType"] as? Int, t > 0 { return true }
                if let t = v["hdr_type"] as? Int, t > 0 { return true }
            }
        }
        return false
    }

    static func buildResult(note: [String: Any], link: String) -> ExtractionResult {
        let title = (note["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? ((note["desc"] as? String) ?? "").prefix(30).description
        let author = dig(note, "user", "nickname") as? String
            ?? dig(note, "user", "nickName") as? String
        // 桌面版数据 cover.url / imageList[].url 为空，必须走 pickImageURL（infoList）
        let cover = pickImageURL(note["cover"] as? [String: Any])
            ?? ((note["imageList"] as? [[String: Any]] ?? []).first).flatMap { pickImageURL($0) }
        var items: [MediaItem] = []
        let type = note["type"] as? String ?? ""
        // HDR 判定：fileId/URL 含 uhdr 路径（UltraHDR 上传）、视频流 hdrType>0（HDR 实况）。
        // 普通 SDR 图文网页渠道无任何 HDR 标识，不做转换。wgth 样式后缀不是 HDR 标识（普通截图笔记也有），勿用。
        let isHdrNote = ((note["imageList"] as? [[String: Any]]) ?? []).contains { img in
            let blob = ((img["fileId"] as? String) ?? "") + "\n" +
                ((img["infoList"] as? [[String: Any]]) ?? []).map { ($0["url"] as? String) ?? "" }
                    .joined(separator: "\n") + "\n" + ((img["url"] as? String) ?? "")
            return blob.contains("uhdr") || hasHdrStream(img)
        }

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
                        referer: "https://www.xiaohongshu.com/",
                        hdr: isHdrNote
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
                    referer: "https://www.xiaohongshu.com/",
                    hdr: isHdrNote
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
