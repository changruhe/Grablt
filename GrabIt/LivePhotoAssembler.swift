import Foundation
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// 将 图片+视频 组装成 Photos 可接受的 Live Photo 素材对：
/// 双方必须携带相同的 ContentIdentifier 元数据，否则保存报 3002。
enum LivePhotoAssembler {
    static func assemble(imageURL: URL, videoURL: URL, forceVideoFrame: Bool = false) throws -> (still: URL, video: URL) {
        let contentID = UUID().uuidString
        let video = try rewrapVideoWithContentID(videoAt: videoURL, contentID: contentID)
        let still: URL
        if forceVideoFrame || isImageTooSmall(imageAt: imageURL, comparedToVideoAt: videoURL) {
            // 平台只给占位缩略图时，用视频首帧做静态图（尺寸与视频一致）
            still = try firstFrameJPEG(videoAt: videoURL, contentID: contentID)
        } else {
            still = try embedContentID(imageAt: imageURL, contentID: contentID)
        }
        return (still, video)
    }

    static func isImageTooSmall(imageAt url: URL, comparedToVideoAt videoURL: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let h = props[kCGImagePropertyPixelHeight] as? Int,
              let w = props[kCGImagePropertyPixelWidth] as? Int else {
            return true
        }
        let asset = AVURLAsset(url: videoURL)
        guard let track = asset.tracks(withMediaType: .video).first else { return false }
        let size = track.naturalSize.applying(track.preferredTransform)
        let videoHeight = abs(size.height), videoWidth = abs(size.width)
        guard videoHeight > 0, videoWidth > 0 else { return false }
        return CGFloat(h) < videoHeight * 0.7 || CGFloat(w) < videoWidth * 0.7
    }

    static func firstFrameJPEG(videoAt url: URL, contentID: String) throws -> URL {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 4000, height: 4000)
        let cgImage = try generator.copyCGImage(at: CMTime(seconds: 0.1, preferredTimescale: 600), actualTime: nil)
        let target = url.deletingPathExtension().appendingPathExtension("frame.jpg")
        let props: [CFString: Any] = [
            kCGImagePropertyMakerAppleDictionary: ["17": contentID],
            kCGImageDestinationLossyCompressionQuality: 0.95,
        ]
        guard let dest = CGImageDestinationCreateWithURL(target as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw GrabError.badResponse("Live Photo 首帧生成失败")
        }
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw GrabError.badResponse("Live Photo 首帧写入失败")
        }
        return target
    }

    static func embedContentID(imageAt url: URL, contentID: String) throws -> URL {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw GrabError.badResponse("Live Photo 图片读取失败")
        }
        let srcProps = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        // 只写最小属性集：MakerNote 要求纯字符串值，避免继承源图数值型条目触发 ImageIO 崩溃
        // Maker 字典的 key 必须是字符串（ImageIO 用 CFStringGetIntValue 解析 key）
        var outProps: [CFString: Any] = [
            kCGImagePropertyMakerAppleDictionary: ["17": contentID],
            kCGImageDestinationLossyCompressionQuality: 0.95,
        ]
        if let orientation = srcProps[kCGImagePropertyOrientation] {
            outProps[kCGImagePropertyOrientation] = orientation
        }
        let target = url.deletingPathExtension().appendingPathExtension("lp.jpg")
        guard let dest = CGImageDestinationCreateWithURL(target as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw GrabError.badResponse("Live Photo 图片处理失败")
        }
        CGImageDestinationAddImage(dest, image, outProps as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw GrabError.badResponse("Live Photo 图片写入失败")
        }
        return target
    }

    static func rewrapVideoWithContentID(videoAt url: URL, contentID: String) throws -> URL {
        let asset = AVURLAsset(url: url)
        let target = url.deletingPathExtension().appendingPathExtension("lp.mov")

        let writer = try AVAssetWriter(outputURL: target, fileType: .mov)
        let cid = AVMutableMetadataItem()
        cid.key = "com.apple.quicktime.content.identifier" as NSString
        cid.keySpace = AVMetadataKeySpace(rawValue: "mdta")
        cid.value = contentID as NSString
        cid.dataType = kCMMetadataBaseDataType_UTF8 as String
        writer.metadata = [cid]

        guard let videoTrack = asset.tracks(withMediaType: .video).first else {
            throw GrabError.badResponse("Live Photo 视频轨道缺失")
        }
        let reader = try AVAssetReader(asset: asset)
        // Photos 对实况视频时长敏感（约 3 秒上限），超长裁剪
        let trackDuration = videoTrack.timeRange.duration
        if CMTimeGetSeconds(trackDuration) > 3.0 {
            reader.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: 3.0, preferredTimescale: 600))
        }
        let readerVideo = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: nil)
        readerVideo.alwaysCopiesSampleData = false
        reader.add(readerVideo)
        var readerAudio: AVAssetReaderTrackOutput?
        if let audioTrack = asset.tracks(withMediaType: .audio).first {
            let out = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: nil)
            out.alwaysCopiesSampleData = false
            reader.add(out)
            readerAudio = out
        }

        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: nil)
        let audioInput = readerAudio != nil ? AVAssetWriterInput(mediaType: .audio, outputSettings: nil) : nil
        // 实况视频必须带音轨（Photos 校验），无声源补一条静音 AAC
        let silentAudioInput: AVAssetWriterInput? = (readerAudio == nil) ? AVAssetWriterInput(
            mediaType: .audio,
            outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVNumberOfChannelsKey: 1,
                AVSampleRateKey: 44_100.0,
                AVEncoderBitRateKey: 64_000,
            ]
        ) : nil
        var formatDescription: CMFormatDescription?
        let specs = [[
            kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String: "mdta/com.apple.quicktime.still-image-time",
            kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String: "com.apple.metadata.datatype.int8",
        ]] as CFArray
        CMMetadataFormatDescriptionCreateWithMetadataSpecifications(
            allocator: kCFAllocatorDefault,
            metadataType: kCMMetadataFormatType_Boxed,
            metadataSpecifications: specs,
            formatDescriptionOut: &formatDescription
        )
        let stillMetaInput = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: formatDescription)
        let adaptor = AVAssetWriterInputMetadataAdaptor(assetWriterInput: stillMetaInput)
        let stillItem = AVMutableMetadataItem()
        stillItem.key = "com.apple.quicktime.still-image-time" as NSString
        stillItem.keySpace = AVMetadataKeySpace(rawValue: "mdta")
        stillItem.value = 0 as NSNumber
        stillItem.dataType = "com.apple.metadata.datatype.int8"
        stillItem.duration = .zero
        let stillGroup = AVTimedMetadataGroup(
            items: [stillItem],
            timeRange: CMTimeRange(start: .zero, duration: .zero)
        )

        writer.add(videoInput)
        if let audioInput { writer.add(audioInput) }
        if let silentAudioInput { writer.add(silentAudioInput) }
        writer.add(stillMetaInput)

        guard writer.startWriting() else {
            throw GrabError.badResponse("Live Photo 视频处理失败: \(writer.error?.localizedDescription ?? "?")")
        }
        reader.startReading()
        writer.startSession(atSourceTime: .zero)
        adaptor.append(stillGroup)

        var failed = false
        let videoQueue = DispatchQueue(label: "lp.video")
        let audioQueue = DispatchQueue(label: "lp.audio")
        let group = DispatchGroup()
        group.enter()
        videoQueue.async {
            defer { group.leave() }
            while let buffer = readerVideo.copyNextSampleBuffer() {
                while !videoInput.isReadyForMoreMediaData && writer.status == .writing {
                    Thread.sleep(forTimeInterval: 0.002)
                }
                if writer.status != .writing { failed = true; return }
                if !videoInput.append(buffer) { failed = true; return }
            }
            videoInput.markAsFinished()
        }
        if let audioInput, let readerAudio {
            group.enter()
            audioQueue.async {
                defer { group.leave() }
                while let buffer = readerAudio.copyNextSampleBuffer() {
                    while !audioInput.isReadyForMoreMediaData && writer.status == .writing {
                        Thread.sleep(forTimeInterval: 0.002)
                    }
                    if writer.status != .writing { failed = true; return }
                    if !audioInput.append(buffer) { failed = true; return }
                }
                audioInput.markAsFinished()
            }
        }
        if let silentAudioInput {
            group.enter()
            audioQueue.async {
                defer { group.leave() }
                // reader.timeRange 未设置时 duration 为 inf/NaN，Int() 转换会直接崩溃（HDR 实况无音轨视频实测）
                var silenceDuration = CMTimeGetSeconds(videoTrack.timeRange.duration)
                if silenceDuration.isNaN || silenceDuration.isInfinite || silenceDuration <= 0 {
                    silenceDuration = 2.0
                }
                appendSilence(to: silentAudioInput, duration: min(silenceDuration, 3.0))
                silentAudioInput.markAsFinished()
            }
        }
        _ = group.wait(timeout: .now() + 180)

        if failed || reader.status == .failed || writer.status == .failed {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: target)
            throw GrabError.badResponse("Live Photo 视频读取失败")
        }
        let finish = DispatchSemaphore(value: 0)
        writer.finishWriting {
            finish.signal()
        }
        _ = finish.wait(timeout: .now() + 180)
        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at: target)
            throw GrabError.badResponse("Live Photo 视频封装失败: \(writer.error?.localizedDescription ?? "超时")")
        }
        return target
    }

    private static func appendSilence(to input: AVAssetWriterInput, duration: Double) {
        let sampleRate = 44_100.0
        var asbd = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 2,
            mFramesPerPacket: 1,
            mBytesPerFrame: 2,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 16,
            mReserved: 0
        )
        var formatDesc: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil,
            magicCookieSize: 0, magicCookie: nil, extensions: nil,
            formatDescriptionOut: &formatDesc
        )
        guard let formatDesc else { return }
        let framesPerChunk = 1024
        let bytesPerChunk = framesPerChunk * 2
        let safeDuration = duration.isFinite ? min(max(duration, 0.5), 3.0) : 2.0
        let totalFrames = Int(sampleRate * safeDuration)
        var frame: Int64 = 0
        let zeroBytes = [UInt8](repeating: 0, count: bytesPerChunk)
        while frame < Int64(totalFrames) {
            let n = min(framesPerChunk, totalFrames - Int(frame))
            guard n > 0 else { break }
            let mem = UnsafeMutableRawPointer.allocate(byteCount: bytesPerChunk, alignment: 16)
            memset(mem, 0, bytesPerChunk)
            var blockBuffer: CMBlockBuffer?
            CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault,
                memoryBlock: mem,
                blockLength: bytesPerChunk,
                blockAllocator: kCFAllocatorDefault,
                customBlockSource: nil,
                offsetToData: 0,
                dataLength: bytesPerChunk,
                flags: 0,
                blockBufferOut: &blockBuffer
            )
            guard let blockBuffer else { mem.deallocate(); return }
            var timing = CMSampleTimingInfo(
                duration: CMTime(value: 1, timescale: 44_100),
                presentationTimeStamp: CMTime(value: frame, timescale: 44_100),
                decodeTimeStamp: .invalid
            )
            var sampleBuffer: CMSampleBuffer?
            CMSampleBufferCreate(
                allocator: kCFAllocatorDefault,
                dataBuffer: blockBuffer,
                dataReady: true,
                makeDataReadyCallback: nil,
                refcon: nil,
                formatDescription: formatDesc,
                sampleCount: n,
                sampleTimingEntryCount: 1,
                sampleTimingArray: &timing,
                sampleSizeEntryCount: 0,
                sampleSizeArray: nil,
                sampleBufferOut: &sampleBuffer
            )
            guard let sampleBuffer else { return }
            while !input.isReadyForMoreMediaData {
                Thread.sleep(forTimeInterval: 0.002)
            }
            if !input.append(sampleBuffer) { return }
            frame += Int64(n)
        }
    }
}
