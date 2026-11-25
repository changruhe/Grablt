import Foundation

final class DownloadProgressDelegate: NSObject, URLSessionDownloadDelegate {
    let onProgress: (Double) -> Void
    init(onProgress: @escaping (Double) -> Void) { self.onProgress = onProgress }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        onProgress(min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {}
}

enum DownloadManager {
    static func download(candidates: [String], referer: String?, kind: MediaKind,
                         progress: @escaping (Double) -> Void, cookie: String? = nil) async throws -> URL {
        var lastError: Error = GrabError.badResponse("没有可用下载地址")
        for candidate in candidates {
            do {
                return try await downloadOne(urlString: candidate, referer: referer, kind: kind, progress: progress, cookie: cookie)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    private static func downloadOne(urlString: String, referer: String?, kind: MediaKind,
                                     progress: @escaping (Double) -> Void, cookie: String? = nil) async throws -> URL {
        guard let url = URL(string: urlString) else {
            throw GrabError.badResponse("下载地址无效")
        }
        var request = URLRequest(url: url, timeoutInterval: 90)
        let ua = (referer ?? "").contains("douyin") ? DouyinWebEngine.desktopUA : DouyinWebEngine.mobileUA
        request.setValue(ua, forHTTPHeaderField: "User-Agent")
        if let referer {
            request.setValue(referer, forHTTPHeaderField: "Referer")
        }
        if let cookie {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        let delegate = DownloadProgressDelegate(onProgress: progress)
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (tmpURL, response) = try await session.download(for: request)
        guard let http = response as? HTTPURLResponse, (200...206).contains(http.statusCode) else {
            throw GrabError.badResponse("下载失败（服务器拒绝）")
        }
        let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if kind == .video && contentType.contains("text/html") {
            throw GrabError.badResponse("返回了网页而非视频")
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: tmpURL.path)[.size] as? Int) ?? 0
        let minSize: Int = kind == .video ? 30_000 : 2_000
        guard size > minSize else {
            throw GrabError.badResponse("下载数据不完整（\(size) 字节）")
        }
        let ext = pathExtension(of: urlString, contentType: contentType, kind: kind)
        let targetDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GrabIt", isDirectory: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        let fileURL = targetDir.appendingPathComponent("\(UUID().uuidString).\(ext)")
        try? FileManager.default.removeItem(at: fileURL)
        try FileManager.default.moveItem(at: tmpURL, to: fileURL)
        progress(1)
        return fileURL
    }

    private static func pathExtension(of urlString: String, contentType: String, kind: MediaKind) -> String {
        let path = URL(string: urlString)?.pathExtension.lowercased() ?? ""
        let known = ["mp4", "jpg", "jpeg", "png", "webp", "heic", "gif", "mov"]
        if known.contains(path) { return path == "jpeg" ? "jpg" : path }
        if contentType.contains("mp4") || contentType.contains("quicktime") { return "mp4" }
        if contentType.contains("webp") { return "webp" }
        if contentType.contains("png") { return "png" }
        if contentType.contains("gif") { return "gif" }
        if contentType.contains("heic") { return "heic" }
        return kind == .video ? "mp4" : "jpg"
    }
}
