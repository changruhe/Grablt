import SwiftUI
import Observation

@MainActor
final class GrabViewModel: ObservableObject {
    @Published var text = ""
    @Published var results: [ExtractionResult] = []
    @Published var isExtracting = false
    @Published var statusMessage: String?
    @Published var errorMessage: String?

    private var saveTasks: [UUID: Task<Void, Never>] = [:]
    private var xhsCookies: String? { LoginStore.shared.cookies(for: .xiaohongshu) }

    func extractAndSave() {
        guard !isExtracting else { return }
        guard let (url, platform) = LinkParser.parse(text) else {
            errorMessage = "没有识别到有效链接，请把分享文案粘贴进来"
            return
        }
        isExtracting = true
        errorMessage = nil
        statusMessage = "正在解析 \(platform.rawValue) 链接…"
        Task {
            do {
                let result: ExtractionResult
                switch platform {
                case .xiaohongshu:
                    result = try await XhsService.extract(url: url, loginCookies: xhsCookies)
                case .douyin:
                    result = try await DouyinService.extract(url: url)
                case .weibo:
                    result = try await WeiboService.extract(url: url)
                case .kuaishou:
                    result = try await KuaishouService.extract(url: url)
                case .unknown:
                    throw GrabError.badResponse("暂不支持该平台")
                }
                withAnimation(.spring(response: 0.5, dampingFraction: 0.85)) {
                    results.insert(result, at: 0)
                }
                statusMessage = "解析成功：\(result.items.count) 个素材"
                saveAll(of: result)
            } catch {
                errorMessage = error.localizedDescription
                statusMessage = nil
                if ProcessInfo.processInfo.environment["GRABIT_AUTOTEST"] != nil {
                    print("AUTOTEST-EXTRACT-ERROR: \(error.localizedDescription)")
                }
            }
            isExtracting = false
        }
    }

    func saveAll(of result: ExtractionResult) {
        let resultID = result.id
        let task = Task { [weak self] in
            try? await PhotoSaver.ensurePermission()
            for item in result.items where item.state == .waiting || Self.isFailedState(item.state) {
                await self?.downloadAndSave(resultID: resultID, itemID: item.id)
            }
            self?.announceAutotest()
        }
        saveTasks[result.id] = task
    }

    func retry(resultID: UUID, itemID: UUID) {
        Task {
            await downloadAndSave(resultID: resultID, itemID: itemID)
            announceAutotest()
        }
    }

    nonisolated private static func isFailedState(_ state: MediaItem.State) -> Bool {
        if case .failed = state { return true }
        return false
    }

    func removeResult(_ id: UUID) {
        saveTasks[id]?.cancel()
        saveTasks[id] = nil
        results.removeAll { $0.id == id }
        if results.isEmpty {
            statusMessage = nil
        }
    }

    func clearResults() {
        for task in saveTasks.values {
            task.cancel()
        }
        saveTasks.removeAll()
        results.removeAll()
        statusMessage = nil
    }

    func updateItem(resultID: UUID, itemID: UUID, _ transform: (inout MediaItem) -> Void) {
        guard let ri = results.firstIndex(where: { $0.id == resultID }),
              let ii = results[ri].items.firstIndex(where: { $0.id == itemID }) else { return }
        transform(&results[ri].items[ii])
    }

    private func downloadAndSave(resultID: UUID, itemID: UUID) async {
        guard let result = results.first(where: { $0.id == resultID }),
              let item = result.items.first(where: { $0.id == itemID }) else { return }
        do {
            if item.kind == .livePhoto {
                updateItem(resultID: resultID, itemID: itemID) { $0.state = .downloading(0) }
                guard let imageURLString = item.imageURL else {
                    throw GrabError.badResponse("Live Photo 缺少图片")
                }
                let still = try await DownloadManager.download(
                    candidates: [imageURLString], referer: item.referer, kind: .image,
                    cookie: item.referer?.contains("xiaohongshu") == true ? xhsCookies : nil
                ) { _ in }
                updateItem(resultID: resultID, itemID: itemID) { $0.livePairImageURL = still }
                let video = try await DownloadManager.download(
                    candidates: item.videoURLs, referer: item.referer, kind: .video,
                    cookie: item.referer?.contains("xiaohongshu") == true ? xhsCookies : nil
                ) { p in
                    Task { @MainActor in
                        self.updateItem(resultID: resultID, itemID: itemID) { $0.state = .downloading(p) }
                    }
                }
                if let dims = MediaProbe.videoSize(of: video) {
                    updateItem(resultID: resultID, itemID: itemID) { $0.width = dims.w; $0.height = dims.h }
                }
                updateItem(resultID: resultID, itemID: itemID) { $0.state = .saving }
                updateItem(resultID: resultID, itemID: itemID) { $0.localFileURL = video }
                try await PhotoSaver.save(item: currentItem(resultID: resultID, itemID: itemID)
                    ?? MediaItem(kind: .livePhoto, previewURL: nil, imageURL: nil, videoURLs: item.videoURLs, referer: item.referer)
                    .withLocal(video, image: still))
                updateItem(resultID: resultID, itemID: itemID) { $0.state = .saved }
                cleanupItemFiles(video: video, still: still)
            } else {
                updateItem(resultID: resultID, itemID: itemID) { $0.state = .downloading(0) }
                let urls = item.kind == .video ? item.videoURLs : [item.imageURL].compactMap { $0 }
                let file = try await DownloadManager.download(
                    candidates: urls, referer: item.referer, kind: item.kind,
                    cookie: item.referer?.contains("xiaohongshu") == true ? xhsCookies : nil
                ) { p in
                    Task { @MainActor in
                        self.updateItem(resultID: resultID, itemID: itemID) { $0.state = .downloading(p) }
                    }
                }
                let dims: (w: Int, h: Int)? = item.kind == .video ? MediaProbe.videoSize(of: file) : MediaProbe.imageSize(of: file)
                if let dims {
                    updateItem(resultID: resultID, itemID: itemID) { $0.width = dims.w; $0.height = dims.h }
                }
                updateItem(resultID: resultID, itemID: itemID) { $0.localFileURL = file }
                updateItem(resultID: resultID, itemID: itemID) { $0.state = .saving }
                try await PhotoSaver.save(item: currentItem(resultID: resultID, itemID: itemID)
                    ?? MediaItem(kind: item.kind, previewURL: nil, imageURL: item.imageURL, videoURLs: item.videoURLs, referer: item.referer)
                    .withLocal(file, image: nil))
                updateItem(resultID: resultID, itemID: itemID) { $0.state = .saved }
                cleanupItemFiles(video: file, still: nil)
            }
        } catch {
            updateItem(resultID: resultID, itemID: itemID) { $0.state = .failed(error.localizedDescription) }
            if ProcessInfo.processInfo.environment["GRABIT_AUTOTEST"] != nil {
                print("AUTOTEST-ITEM-ERROR [\(item.kind.rawValue)]: \(error.localizedDescription)")
            }
        }
    }

    /// 素材已存入相册后清理本地临时文件
    private func cleanupItemFiles(video: URL?, still: URL?) {
        var paths: [URL] = []
        if let video {
            paths.append(video)
            let base = video.deletingPathExtension()
            paths.append(base.appendingPathExtension("lp.mov"))
            paths.append(base.appendingPathExtension("frame.jpg"))
        }
        if let still {
            paths.append(still)
            paths.append(still.deletingPathExtension().appendingPathExtension("lp.jpg"))
        }
        for path in paths {
            try? FileManager.default.removeItem(at: path)
        }
    }

    private func currentItem(resultID: UUID, itemID: UUID) -> MediaItem? {
        results.first(where: { $0.id == resultID })?.items.first(where: { $0.id == itemID })
    }

    private func announceAutotest() {
        guard ProcessInfo.processInfo.environment["GRABIT_AUTOTEST"] != nil else { return }
        let all = results.flatMap(\.items)
        let saved = all.filter { $0.state == .saved }.count
        let failed = all.filter { Self.isFailedState($0.state) }.count
        print("AUTOTEST-STATUS saved=\(saved) failed=\(failed) total=\(all.count)")
    }

    func runAutotestIfNeeded() {
        guard let raw = ProcessInfo.processInfo.environment["GRABIT_AUTOTEST"] else { return }
        let links = raw.split(separator: "|").map(String.init).filter { !$0.isEmpty }
        guard !links.isEmpty else { return }
        print("AUTOTEST-START links=\(links.count)")
        Task {
            for link in links {
                let priorCount = results.count
                text = link
                while isExtracting {
                    try? await Task.sleep(for: .seconds(0.5))
                }
                extractAndSave()
                let insertDeadline = Date().addingTimeInterval(60)
                while results.count <= priorCount && Date() < insertDeadline {
                    try? await Task.sleep(for: .seconds(0.5))
                }
                let resultID = results.first?.id
                if let resultID {
                    let settleDeadline = Date().addingTimeInterval(300)
                    while Date() < settleDeadline,
                        results.first(where: { $0.id == resultID })?.items.contains(where: {
                            if case .waiting = $0.state { return true }
                            if case .downloading = $0.state { return true }
                            if case .saving = $0.state { return true }
                            return false
                        }) == true {
                        try? await Task.sleep(for: .seconds(1))
                    }
                }
            }
            print("AUTOTEST-FINISHED")
        }
    }
}

extension MediaItem {
    func withLocal(_ file: URL, image: URL?) -> MediaItem {
        var copy = self
        copy.localFileURL = file
        copy.livePairImageURL = image ?? livePairImageURL
        return copy
    }
}
