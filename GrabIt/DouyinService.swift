import Foundation
import WebKit

@MainActor
final class DouyinWebEngine: NSObject {
    nonisolated static let desktopUA =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    nonisolated static let mobileUA =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 27_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/27.0 Mobile/15E148 Safari/604.1"

    private var webView: WKWebView?
    private let interceptScript = """
    (function(){
      if (window.__GRAB_INSTALLED__) return; window.__GRAB_INSTALLED__ = true;
      window.__GRAB_DATA__ = [];
      function hit(u){ return String(u).indexOf('aweme/detail') >= 0 || String(u).indexOf('item_info') >= 0 || String(u).indexOf('iteminfo') >= 0; }
      function keep(u, body){ try { window.__GRAB_DATA__.push({url: String(u), body: String(body)}); } catch(e){} }
      var ox = XMLHttpRequest.prototype.open, os = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.open = function(m, u){ this.__gu = u; return ox.apply(this, arguments); };
      XMLHttpRequest.prototype.send = function(){
        var self = this;
        this.addEventListener('load', function(){ if (hit(self.__gu)) keep(self.__gu, self.responseText); });
        return os.apply(this, arguments);
      };
      if (window.fetch) {
        var of = window.fetch;
        window.fetch = function(){
          var u = arguments[0];
          var p = of.apply(this, arguments);
          if (hit(u)) { p.then(function(r){ r.clone().text().then(function(t){ keep(u, t); }); }); }
          return p;
        };
      }
    })();
    """

    private func ensureWebView() -> WKWebView {
        if let webView { return webView }
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.websiteDataStore = .nonPersistent()
        let script = WKUserScript(source: interceptScript, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        config.userContentController.addUserScript(script)
        let wv = WKWebView(frame: .init(x: 0, y: 0, width: 390, height: 844), configuration: config)
        wv.customUserAgent = Self.desktopUA
        webView = wv
        return wv
    }

    func run(url: String, timeout: TimeInterval = 35) async throws -> String {
        let wv = ensureWebView()
        wv.stopLoading()
        wv.load(URLRequest(url: URL(string: url)!))
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            try await Task.sleep(for: .seconds(1))
            let payload: String? = try? await wvEval()
            if let payload, !payload.isEmpty, payload != "[]" {
                return payload
            }
        }
        throw GrabError.badResponse("抖音页面加载超时，请重试")
    }

    private func wvEval() async throws -> String {
        guard let webView else { return "" }
        return try await withCheckedThrowingContinuation { cont in
            webView.evaluateJavaScript(
                "JSON.stringify((window.__GRAB_DATA__||[]).map(function(x){return x.body}).filter(Boolean))",
                completionHandler: { result, _ in
                    cont.resume(returning: (result as? String) ?? "")
                }
            )
        }
    }

    func scrapeDOM() async throws -> String {
        guard let webView else { return "" }
        let js = """
        JSON.stringify((function(){
          var out = {sources: [], poster: null, title: document.title || ''};
          document.querySelectorAll('video').forEach(function(v){
            if (v.poster) out.poster = v.poster;
            if (v.src) out.sources.push(v.src);
            v.querySelectorAll('source').forEach(function(s){ if (s.src) out.sources.push(s.src); });
          });
          return out;
        })())
        """
        let result: Any? = try? await webView.evaluateJavaScript(js)
        return (result as? String) ?? ""
    }
}

enum DouyinService {
    static let referer = "https://www.douyin.com/"

    static func extract(url: String) async throws -> ExtractionResult {
        // 访客身份先行：无 ttwid 时短链易被风控跳验证页导致解析不到作品 ID
        let cookie = try? await ensureTtwid()
        let id = try await resolveId(url: url, cookie: cookie)
        // ① APP feed 接口：图集实况（images[].video）数据最全，SSR 分享页不含实况
        for host in ["https://api5-normal-c-hl.amemv.com", "https://aweme.snssdk.com"] {
            for aid in ["6383", "1128"] {
                if let data = try? await fetchJSON(url: "\(host)/aweme/v1/feed/?aweme_id=\(id)&aid=\(aid)", ua: Self.iPhoneUA),
                   let item = findAwemeItem(data, id: id),
                   let result = buildResult(detail: item, link: url) {
                    return result
                }
            }
        }
        // ② web detail 接口
        if let data = try? await fetchJSON(
            url: "https://www.douyin.com/aweme/v1/web/aweme/detail/?aweme_id=\(id)&aid=6383",
            ua: Self.windowsUA,
            extra: ["Origin": "https://open.douyin.com", "Referer": "https://open.douyin.com/"]),
           let detail = data["aweme_detail"] as? [String: Any],
           let result = buildResult(detail: detail, link: url) {
            return result
        }
        // ③ 纯 HTTP 分享页 SSR 兜底（快；WebView 路径慢且图文页会误抓到视频）
        for path in ["share/video", "share/note"] {
            if let html = try? await fetchSharePage(path: path, id: id, cookie: cookie),
               let item = parseRouterItem(html),
               let result = buildResult(detail: item, link: url) {
                return result
            }
        }
        // WebView 兜底
        let engine = await DouyinWebEngine()
        for path in ["share/video", "share/note"] {
            let shareURL = "https://www.iesdouyin.com/\(path)/\(id)/"
            if let payloads = try? await engine.run(url: shareURL),
               let result = parsePayloads(payloads, id: id, link: url) {
                return result
            }
        }
        if let domJSON = try? await engine.scrapeDOM(),
           let data = domJSON.data(using: .utf8),
           let dom = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            var sources = (dom["sources"] as? [String]) ?? []
            sources = sources.filter { !$0.isEmpty }
            if !sources.isEmpty {
                let title = ((dom["title"] as? String) ?? "").replacingOccurrences(of: " - 抖音", with: "")
                return ExtractionResult(
                    platform: .douyin,
                    title: title.isEmpty ? "抖音作品" : title,
                    author: nil,
                    coverURL: dom["poster"] as? String,
                    items: [MediaItem(kind: .video, previewURL: dom["poster"] as? String, videoURLs: sources, referer: referer)],
                    link: url
                )
            }
        }
        throw GrabError.badResponse("抖音数据解析失败，请重试或换链接")
    }

    private static var cachedTtwid: String?

    /// 注册访客身份拿 ttwid（进程内缓存）
    static func ensureTtwid() async throws -> String? {
        if let cachedTtwid { return cachedTtwid }
        var request = URLRequest(url: URL(string: "https://ttwid.bytedance.com/ttwid/union/register/")!, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue(DouyinWebEngine.mobileUA, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload = #"{"region":"cn","aid":1768,"needFid":false,"service":"www.ixigua.com","migrate_info":{"ticket":"","source":"node"},"cbUrlProtocol":"https","union":true}"#
        request.httpBody = payload.data(using: .utf8)
        let (_, response) = try await URLSession.shared.data(for: request)
        let http = response as? HTTPURLResponse
        let setCookies = http?.value(forHTTPHeaderField: "Set-Cookie") ?? ""
        if let range = setCookies.range(of: "ttwid=[^;]+", options: .regularExpression) {
            let cookie = String(setCookies[range])
            cachedTtwid = cookie
            return cookie
        }
        return nil
    }

    static let iPhoneUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
    static let windowsUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36"

    private static func fetchJSON(url: String, ua: String, extra: [String: String] = [:]) async throws -> [String: Any]? {
        var request = URLRequest(url: URL(string: url)!, timeoutInterval: 15)
        request.setValue(ua, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
        for (k, v) in extra { request.setValue(v, forHTTPHeaderField: k) }
        let (data, _) = try await URLSession.shared.data(for: request)
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private static func findAwemeItem(_ data: [String: Any]?, id: String) -> [String: Any]? {
        guard let list = data?["aweme_list"] as? [[String: Any]] else { return nil }
        return list.first { ($0["aweme_id"] as? String) == id }
    }

    static func fetchSharePage(path: String, id: String, cookie: String?) async throws -> String {
        let urlString = "https://www.iesdouyin.com/\(path)/\(id)/"
        var request = URLRequest(url: URL(string: urlString)!, timeoutInterval: 20)
        request.setValue(DouyinWebEngine.mobileUA, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
        if let cookie { request.setValue(cookie, forHTTPHeaderField: "Cookie") }
        let (data, _) = try await URLSession.shared.data(for: request)
        guard let html = String(data: data, encoding: .utf8) else {
            throw GrabError.badResponse("抖音分享页读取失败")
        }
        return html
    }

    /// 从 SSR 的 _ROUTER_DATA 取作品对象（视频页 / 图文页结构一致）
    static func parseRouterItem(_ html: String) -> [String: Any]? {
        guard let marker = html.range(of: "window._ROUTER_DATA") else { return nil }
        guard let eq = html[marker.upperBound...].firstIndex(of: "=") else { return nil }
        let afterEq = html[html.index(after: eq)...]
        guard let end = afterEq.range(of: "</script>") else { return nil }
        var json = String(afterEq[..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        if json.hasSuffix(";") { json.removeLast() }
        json = json.replacingOccurrences(of: "undefined", with: "null")
        guard let data = json.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let loader = root["loaderData"] as? [String: Any] else { return nil }
        for (_, page) in loader {
            guard let page = page as? [String: Any] else { continue }
            let info = (page["videoInfoRes"] as? [String: Any]) ?? (page["noteInfoRes"] as? [String: Any])
            guard let info,
                  let list = info["item_list"] as? [[String: Any]],
                  let first = list.first else { continue }
            return first
        }
        return nil
    }

    static func resolveId(url: String, cookie: String? = nil) async throws -> String {
        let patterns = [
            #"/(?:share/)?(?:video|note)/([0-9]{15,25})"#,
            #"/(?:videos|notes)/([0-9]{15,25})"#,
            #"modal_id=([0-9]{15,25})"#,
        ]
        for p in patterns {
            if let regex = try? NSRegularExpression(pattern: p),
               let m = regex.firstMatch(in: url, options: [], range: NSRange(url.startIndex..., in: url)),
               m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: url) {
                return String(url[r])
            }
        }
        var request = URLRequest(url: URL(string: url)!, timeoutInterval: 20)
        request.setValue(DouyinWebEngine.mobileUA, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
        if let cookie { request.setValue(cookie, forHTTPHeaderField: "Cookie") }
        let (data, response) = try await URLSession.shared.data(for: request)
        if let finalURL = response.url?.absoluteString {
            for p in patterns {
                if let regex = try? NSRegularExpression(pattern: p),
                   let m = regex.firstMatch(in: finalURL, options: [], range: NSRange(finalURL.startIndex..., in: finalURL)),
                   m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: finalURL) {
                    return String(finalURL[r])
                }
            }
            // 兜底：最终 URL 里任意 19 位作品号（路径/查询参数格式变化时）
            if let regex = try? NSRegularExpression(pattern: #"[?&/]([0-9]{19})(?=[/?&#]|$)"#),
               let m = regex.firstMatch(in: finalURL, options: [], range: NSRange(finalURL.startIndex..., in: finalURL)),
               m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: finalURL) {
                return String(finalURL[r])
            }
        }
        // 再兜底：页面 JS 里的作品 id
        if let body = String(data: data, encoding: .utf8) {
            if let regex = try? NSRegularExpression(pattern: #""aweme_id"\s*:\s*"([0-9]{15,25})""#),
               let m = regex.firstMatch(in: body, options: [], range: NSRange(body.startIndex..., in: body)),
               m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: body) {
                return String(body[r])
            }
        }
        throw GrabError.badResponse("无法从链接中解析抖音作品 ID")
    }

    static func parsePayloads(_ payloadsJSON: String, id: String, link: String) -> ExtractionResult? {
        guard let data = payloadsJSON.data(using: .utf8),
              let payloads = try? JSONSerialization.jsonObject(with: data) as? [String] else { return nil }
        for payload in payloads {
            guard let body = payload.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { continue }
            let detail = (obj["aweme_detail"] as? [String: Any])
                ?? ((obj["item_list"] as? [[String: Any]])?.first)
                ?? dig(obj, "aweme_detail")
            if let detail, let result = buildResult(detail: detail, link: link) {
                return result
            }
        }
        return nil
    }

    private static func dig(_ json: [String: Any], _ key: String) -> [String: Any]? {
        json[key] as? [String: Any]
    }

    static func gearScore(_ gear: String, bitrate: Int) -> Int {
        let parts = gear.split(separator: "_")
        var height = 0
        for p in parts {
            if let n = Int(p), n >= 240, n <= 4320 { height = n; break }
        }
        var score = height * 100
        if gear.contains("normal") { score += 50 }
        if gear.contains("low") || gear.contains("lower") { score -= 30 }
        if gear.contains("adapt") { score -= 10 }
        if bitrate > 0 { score += min(50, bitrate / 400_000) }
        return score
    }

    /// 图集实况视频地址：来源 image.video / image.video_play_addr / image.video_download_addr，
    /// 取 play_addr/play_addr_h264/play_addr_lowbr/download_addr 的直链或 uri（走 iesdouyin play 接口），过滤 mp3
    private static func extractLiveVideoURLs(from image: [String: Any]) -> [String] {
        var video: [String: Any]?
        if let v = image["video"] as? [String: Any] {
            video = v
        } else if let pa = image["video_play_addr"] as? [String: Any] {
            video = ["play_addr": pa]
        } else if let da = image["video_download_addr"] as? [String: Any] {
            video = ["download_addr": da]
        }
        guard let video else { return [] }
        var out: [String] = []
        for key in ["play_addr", "play_addr_h264", "play_addr_lowbr", "download_addr"] {
            guard let addr = video[key] as? [String: Any] else { continue }
            if let urls = addr["url_list"] as? [String] {
                out += urls.filter { !$0.isEmpty && !$0.lowercased().contains(".mp3") }
                    .map { $0.replacingOccurrences(of: "playwm", with: "play") }
            }
            if out.isEmpty, let uri = addr["uri"] as? String, !uri.isEmpty,
               !uri.hasPrefix("http"), !uri.lowercased().contains("mp3") {
                out.append(douyinPlayURL(uri))
            }
        }
        if out.isEmpty, let vid = video["vid"] as? String, !vid.isEmpty, !vid.lowercased().contains("mp3") {
            out.append(vid.hasPrefix("http") ? vid : douyinPlayURL(vid))
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0).inserted }
    }

    private static func douyinPlayURL(_ videoId: String) -> String {
        "https://www.iesdouyin.com/aweme/v1/play/?video_id=\(videoId)&ratio=1080p&line=0&is_play_url=1&watermark=0&source=PackSourceEnum_PUBLISH"
    }

    static func buildResult(detail: [String: Any], link: String) -> ExtractionResult? {
        let desc = (detail["desc"] as? String) ?? ""
        let author = dig(detail, "author")?["nickname"] as? String
            ?? dig(detail, "author")?["nick_name"] as? String
        let images = detail["images"] as? [[String: Any]] ?? []
        let video = detail["video"] as? [String: Any]

        var items: [MediaItem] = []
        if !images.isEmpty {
            for img in images {
                var urls = (img["url_list"] as? [String]) ?? []
                if let preferred = urls.first(where: { $0.contains("heic") || $0.contains("jpeg") || $0.contains("jpg") }) {
                    urls = [preferred] + urls.filter { $0 != preferred }
                }
                guard let imageURL = urls.first else { continue }
                let liveVideoURLs = extractLiveVideoURLs(from: img)
                items.append(MediaItem(
                    kind: liveVideoURLs.isEmpty ? .image : .livePhoto,
                    previewURL: imageURL,
                    imageURL: imageURL,
                    videoURLs: liveVideoURLs,
                    width: img["width"] as? Int,
                    height: img["height"] as? Int,
                    referer: referer
                ))
            }
        } else if let video {
            var candidates: [String] = []
            var gearList: [(score: Int, urls: [String])] = []
            if let bitRates = video["bit_rate"] as? [[String: Any]] {
                for br in bitRates {
                    let gear = (br["gear_name"] as? String) ?? ""
                    let bitrate = (br["bitrate"] as? Int) ?? 0
                    if let playAddr = br["play_addr"] as? [String: Any],
                       let urls = playAddr["url_list"] as? [String], !urls.isEmpty {
                        gearList.append((gearScore(gear, bitrate: bitrate), urls))
                    }
                }
            }
            for entry in gearList.sorted(by: { $0.score > $1.score }) {
                candidates += entry.urls
            }
            if let playAddr = video["play_addr"] as? [String: Any],
               let urls = playAddr["url_list"] as? [String] {
                candidates += urls
            }
            var seen = Set<String>()
            candidates = candidates
                .map { $0.replacingOccurrences(of: "playwm", with: "play") }
                .filter { seen.insert($0).inserted }
            guard !candidates.isEmpty else { return nil }
            let coverURL = (dig(video, "cover")?["url_list"] as? [String])?.first
                ?? (dig(video, "origin_cover")?["url_list"] as? [String])?.first
                ?? (dig(video, "dynamic_cover")?["url_list"] as? [String])?.first
            items.append(MediaItem(
                kind: .video,
                previewURL: coverURL,
                videoURLs: candidates,
                referer: referer
            ))
        }

        guard !items.isEmpty else { return nil }
        return ExtractionResult(
            platform: .douyin,
            title: desc.isEmpty ? "抖音作品" : String(desc.prefix(40)),
            author: author,
            coverURL: items.first?.previewURL,
            items: items,
            link: link
        )
    }
}
