import Foundation

enum Platform: String, Codable {
    case xiaohongshu = "小红书"
    case douyin = "抖音"
    case weibo = "微博"
    case kuaishou = "快手"
    case unknown = "未知"

    var icon: String {
        switch self {
        case .xiaohongshu: return "book.fill"
        case .douyin: return "music.note"
        case .weibo: return "bubble.left.and.bubble.right.fill"
        case .kuaishou: return "play.rectangle.fill"
        case .unknown: return "questionmark"
        }
    }

    var tint: String {
        switch self {
        case .xiaohongshu: return "FF2442"
        case .douyin: return "00F5EA"
        case .weibo: return "E6162D"
        case .kuaishou: return "FF7900"
        case .unknown: return "8E8E93"
        }
    }
}

enum MediaKind: String, Codable {
    case video = "视频"
    case image = "图片"
    case livePhoto = "Live Photo"
}

struct MediaItem: Identifiable {
    let id = UUID()
    let kind: MediaKind
    var previewURL: String?
    var imageURL: String?
    var videoURLs: [String] = []
    var width: Int?
    var height: Int?
    var referer: String?
    var hdr = false

    enum State: Equatable {
        case waiting
        case downloading(Double)
        case saving
        case saved
        case failed(String)
    }
    var state: State = .waiting
    var progressText: String = ""
    var localFileURL: URL?
    var livePairImageURL: URL?
}

struct ExtractionResult: Identifiable {
    let id = UUID()
    let platform: Platform
    var title: String
    var author: String?
    var coverURL: String?
    var items: [MediaItem]
    var link: String
    var createdAt = Date()

    var kindSummary: String {
        let counts = Dictionary(grouping: items, by: \.kind).mapValues(\.count)
        let parts: [String] = [
            counts[.video].map { "\($0) 视频" },
            counts[.image].map { "\($0) 图片" },
            counts[.livePhoto].map { "\($0) Live" },
        ].compactMap { $0 }
        return parts.joined(separator: " · ")
    }
}
