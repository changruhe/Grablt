import Foundation
import Photos
import ImageIO
import AVFoundation
import UniformTypeIdentifiers

/** 探测本地媒体文件的实际分辨率（用于结果行展示） */
enum MediaProbe {
    static func imageSize(of file: URL) -> (w: Int, h: Int)? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (w, h)
    }

    static func videoSize(of file: URL) -> (w: Int, h: Int)? {
        let asset = AVURLAsset(url: file)
        guard let track = asset.tracks(withMediaType: .video).first else { return nil }
        let size = track.naturalSize.applying(track.preferredTransform)
        let w = Int(abs(size.width).rounded())
        let h = Int(abs(size.height).rounded())
        guard w > 0, h > 0 else { return nil }
        return (w, h)
    }
}

enum PhotoSaver {
    static func ensurePermission() async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw GrabError.badResponse("没有相册写入权限，请到设置中开启")
        }
    }

    static func save(item: MediaItem) async throws {
        switch item.kind {
        case .video:
            guard let fileURL = item.localFileURL else { throw GrabError.badResponse("视频尚未下载") }
            try await saveVideo(fileURL)
        case .image:
            guard let fileURL = item.localFileURL else { throw GrabError.badResponse("图片尚未下载") }
            try await saveImage(fileURL, hdr: item.hdr)
        case .livePhoto:
            guard let image = item.livePairImageURL,
                  let video = item.localFileURL else {
                throw GrabError.badResponse("Live Photo 素材不完整")
            }
            // 桌面版 nd_dft 图源干净且与笔记封面一致，直接用原图；只有回退到带水印 h5 图源时才用视频首帧
            let isXhs = item.referer?.contains("xiaohongshu") == true
            let forceFrame = isXhs && !(item.imageURL?.contains("nd_dft") ?? false)
            let pair = try LivePhotoAssembler.assemble(imageURL: image, videoURL: video, forceVideoFrame: forceFrame)
            try await saveLivePhoto(imageURL: pair.still, videoURL: pair.video, hdr: item.hdr)
        }
    }

    private static func saveVideo(_ fileURL: URL) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .video, fileURL: fileURL, options: nil)
        }
    }

    private static func saveImage(_ fileURL: URL, hdr: Bool = false) async throws {
        let target: URL
        if hdr {
            // HDR 笔记：转 UltraHDR 增益图 JPEG（相册原生 HDR 显示）
            let data = try Data(contentsOf: fileURL)
            let ultra = try PseudoHdr.makeUltraHDR(jpegData: data)
            let ultraURL = fileURL.deletingLastPathComponent()
                .appendingPathComponent(UUID().uuidString).appendingPathExtension("jpg")
            try ultra.write(to: ultraURL)
            target = ultraURL
        } else {
            target = try normalizeImage(fileURL)
        }
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .photo, fileURL: target, options: nil)
        }
    }

    private static func saveLivePhoto(imageURL: URL, videoURL: URL, hdr: Bool = false) async throws {
        var still = imageURL
        if hdr {
            // 静图转 UltraHDR（增益图），与实况视频配对保存
            let data = try Data(contentsOf: imageURL)
            let ultra = try PseudoHdr.makeUltraHDR(jpegData: data)
            let ultraURL = imageURL.deletingLastPathComponent()
                .appendingPathComponent(UUID().uuidString).appendingPathExtension("jpg")
            try ultra.write(to: ultraURL)
            still = ultraURL
        }
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let photoOptions = PHAssetResourceCreationOptions()
            photoOptions.shouldMoveFile = false
            request.addResource(with: .photo, fileURL: still, options: photoOptions)
            let videoOptions = PHAssetResourceCreationOptions()
            videoOptions.shouldMoveFile = false
            request.addResource(with: .pairedVideo, fileURL: videoURL, options: videoOptions)
        }
    }

    private static func normalizeImage(_ fileURL: URL) throws -> URL {
        let ext = fileURL.pathExtension.lowercased()
        if ["jpg", "jpeg", "png", "heic"].contains(ext) {
            return fileURL
        }
        guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw GrabError.badResponse("图片格式无法识别（\(ext)）")
        }
        let target = fileURL.deletingPathExtension().appendingPathExtension("jpg")
        guard let dest = CGImageDestinationCreateWithURL(target as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw GrabError.badResponse("图片转换失败")
        }
        let props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.95,
        ]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw GrabError.badResponse("图片转换失败")
        }
        return target
    }
}
