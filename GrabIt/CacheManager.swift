import Foundation

enum CacheManager {
    static var cacheDirectory: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("GrabIt", isDirectory: true)
    }

    static func cacheSizeBytes() -> Int64 {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]
        ) else { return 0 }
        var total: Int64 = 0
        for file in files {
            if let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
               values.isRegularFile == true {
                total += Int64(values.fileSize ?? 0)
            }
        }
        return total
    }

    static func formattedSize() -> String {
        let bytes = cacheSizeBytes()
        let mb = Double(bytes) / 1_048_576
        if mb >= 1 {
            return String(format: "%.1f MB", mb)
        }
        return "\(bytes / 1024) KB"
    }

    static func clear() {
        try? FileManager.default.removeItem(at: cacheDirectory)
    }

    static func removeFile(at url: URL?) {
        guard let url else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
