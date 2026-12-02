import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers

/// 伪 HDR：SDR JPEG → ISO 21496-1 / UltraHDR 增益图 JPEG（iOS 18+ / 安卓 14+ 相册原生 HDR 显示）。
/// 结构按 google/libultrahdr JpegR 布局逐字节对齐。仅用于明确为 HDR 的笔记。
enum PseudoHdr {
    static let strength = 3.5
    private static let offset = 1.0 / 64.0

    private static func srgbToLinear(_ c: Double) -> Double {
        let v = c / 255.0
        return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }

    private static func smoothstep(_ e0: Double, _ e1: Double, _ x: Double) -> Double {
        let t = min(max((x - e0) / (e1 - e0), 0.0), 1.0)
        return t * t * (3.0 - 2.0 * t)
    }

    /// SDR JPEG 数据 → UltraHDR JPEG 数据（主图字节原样保留，含 EXIF/ContentIdentifier）
    static func makeUltraHDR(jpegData: Data) throws -> Data {
        guard let imgSrc = CGImageSourceCreateWithData(jpegData as CFData, nil),
              let cg = CGImageSourceCreateImageAtIndex(imgSrc, 0, nil) else {
            throw GrabError.badResponse("HDR 图片解码失败")
        }
        // 源图可能是 WEBP（wgth 样式）等非 JPEG 格式：主图必须是真正的 JPEG，否则相册只能
        // 渲染内嵌缩略图（巨糊）甚至拒收（3302）。先全分辨率重编码为 JPEG。
        let b0 = [UInt8](jpegData.prefix(2))
        let primarySource: Data
        if b0 == [0xFF, 0xD8] {
            primarySource = jpegData
        } else {
            let pbuf = NSMutableData()
            guard let pdst = CGImageDestinationCreateWithData(pbuf, UTType.jpeg.identifier as CFString, 1, nil) else {
                throw GrabError.badResponse("HDR 主图转码失败")
            }
            CGImageDestinationAddImage(pdst, cg, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
            guard CGImageDestinationFinalize(pdst) else { throw GrabError.badResponse("HDR 主图转码失败") }
            primarySource = pbuf as Data
        }
        let w = cg.width
        let h = cg.height
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: &rgba, width: w, height: h, bitsPerComponent: 8,
                            bytesPerRow: w * 4, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))

        // 增益图计算（1/2 分辨率）：rec = log2((L*gain+off)/(L+off))，归一化到 [0,1]
        let gw = w / 2
        let gh = h / 2
        var gmPix = [UInt8](repeating: 0, count: gw * gh)
        var maxRec = 0.05
        var luma = [Double](repeating: 0, count: gw * gh)
        for gy in 0..<gh {
            for gx in 0..<gw {
                let x = min(gx * 2, w - 1)
                let y = min(gy * 2, h - 1)
                let i = (y * w + x) * 4
                let lr = srgbToLinear(Double(rgba[i]))
                let lg = srgbToLinear(Double(rgba[i + 1]))
                let lb = srgbToLinear(Double(rgba[i + 2]))
                let l = 0.2126 * lr + 0.7152 * lg + 0.0722 * lb
                let g = 1.0 + strength * pow(smoothstep(0.20, 1.0, l), 1.3)
                let rec = log((l * g + offset) / (l + offset)) / log(2)
                if rec > maxRec { maxRec = rec }
                luma[gy * gw + gx] = rec
            }
        }
        for i in 0..<(gw * gh) {
            gmPix[i] = UInt8(min(max(luma[i] / maxRec * 255 + 0.5, 0), 255))
        }

        // 灰度增益图 JPEG
        let gmData = Data(gmPix)
        let gmCG = CGImage(width: gw, height: gh, bitsPerComponent: 8, bitsPerPixel: 8,
                           bytesPerRow: gw, space: CGColorSpaceCreateDeviceGray(),
                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                           provider: CGDataProvider(data: gmData as CFData)!, decode: nil,
                           shouldInterpolate: false, intent: .defaultIntent)!
        let gbuf = NSMutableData()
        guard let gdst = CGImageDestinationCreateWithData(gbuf, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw GrabError.badResponse("HDR 增益图编码失败")
        }
        CGImageDestinationAddImage(gdst, gmCG, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
        guard CGImageDestinationFinalize(gdst) else { throw GrabError.badResponse("HDR 增益图写入失败") }
        let gmJpeg = gbuf as Data

        let gainmap = assembleGainmap(gmJpeg: gmJpeg, maxRec: maxRec)
        return assemble(primary: primarySource, gainmap: gainmap, maxRec: maxRec)
    }

    private static func app1(_ payload: [UInt8]) -> [UInt8] {
        let ns = Array("http://ns.adobe.com/xap/1.0/\u{0000}".utf8)
        let len = 2 + ns.count + payload.count
        return [0xFF, 0xE1, UInt8((len >> 8) & 0xFF), UInt8(len & 0xFF)] + ns + payload
    }

    private static func app2(_ payload: [UInt8]) -> [UInt8] {
        let len = 2 + payload.count
        return [0xFF, 0xE2, UInt8((len >> 8) & 0xFF), UInt8(len & 0xFF)] + payload
    }

    /// 增益图元数据装配：SOI + XMP(参数) + ISO(二进制包) + 去掉 SOI 的灰度 JPEG
    static func assembleGainmap(gmJpeg: Data, maxRec: Double) -> Data {
        let m = String(format: "%.6f", maxRec)
        let xmp = (
            "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\" x:xmptk=\"Adobe XMP Core 5.1.2\">" +
            "<rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\">" +
            "<rdf:Description rdf:about=\"\" xmlns:hdrgm=\"http://ns.adobe.com/hdr-gain-map/1.0/\" " +
            "hdrgm:Version=\"1.0\" hdrgm:GainMapMin=\"0\" hdrgm:GainMapMax=\"\(m)\" hdrgm:Gamma=\"1\" " +
            "hdrgm:OffsetSDR=\"0.015625\" hdrgm:OffsetHDR=\"0.015625\" " +
            "hdrgm:HDRCapacityMin=\"0\" hdrgm:HDRCapacityMax=\"\(m)\" " +
            "hdrgm:BaseRenditionIsHDR=\"False\"/>" +
            "</rdf:RDF></x:xmpmeta>"
        ).utf8
        var iso = Array("urn:iso:std:iso:ts:21496:-1\u{0000}".utf8)
        iso += isoPacket(maxRec: maxRec)
        var out: [UInt8] = [0xFF, 0xD8]
        out += app1(Array(xmp))
        out += app2(iso)
        out += [UInt8](gmJpeg)[2...]
        return Data(out)
    }

    /// ISO 21496-1 二进制元数据包（单通道，与 python 样片一致）
    private static func isoPacket(maxRec: Double) -> [UInt8] {
        func frac(_ v: Double) -> (Int, Int) { (Int((v * 1_000_000).rounded()), 1_000_000) }
        var out: [UInt8] = [0, 0, 0, 0]   // min_version, writer_version
        out.append(0)                     // flags
        func u32(_ v: Int) { out += [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
        u32(0); u32(1)                                    // baseHdrHeadroom 0
        let (na, da) = frac(maxRec); u32(na); u32(da)    // alternateHdrHeadroom
        u32(0); u32(1)                                    // gainMapMin 0
        let (nx, dx) = frac(maxRec); u32(nx); u32(dx)     // gainMapMax
        u32(1); u32(1)                                    // gamma 1
        u32(1); u32(64)                                   // baseOffset 1/64
        u32(1); u32(64)                                   // alternateOffset 1/64
        return out
    }

    /// 组装（与 python v2 样片逐字节一致）：head = SOI+APP0+XMP+ISO+mid；MPF 紧贴 SOS；增益图追加
    static func assemble(primary: Data, gainmap: Data, maxRec: Double) -> Data {
        let b = [UInt8](primary)
        var insertAt = 2
        if b.count > 6, b[2] == 0xFF, b[3] == 0xE0 {
            insertAt = 4 + ((Int(b[4]) << 8) | Int(b[5]))
        }
        var sos = -1
        var scan = insertAt
        while scan + 4 < b.count {
            if b[scan] != 0xFF { scan += 1; continue }
            let marker = b[scan + 1]
            if marker == 0xD9 || marker == 0xDA { sos = scan; break }
            if marker == 0x01 || (0xD0...0xD7).contains(marker) { scan += 2; continue }
            scan += 2 + ((Int(b[scan + 2]) << 8) | Int(b[scan + 3]))
        }
        guard sos > 0 else { return primary }
        let app0 = Array(b[2..<insertAt])
        let mid = Array(b[insertAt..<sos])
        let tail = Array(b[sos...])

        // 主图 XMP：仅 Version + Container（参数在增益图自己的 XMP 里）
        let xmp = (
            "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\" x:xmptk=\"Adobe XMP Core 5.1.2\">" +
            "<rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\">" +
            "<rdf:Description xmlns:Container=\"http://ns.google.com/photos/1.0/container/\" " +
            "xmlns:Item=\"http://ns.google.com/photos/1.0/container/item/\" " +
            "xmlns:hdrgm=\"http://ns.adobe.com/hdr-gain-map/1.0/\" hdrgm:Version=\"1.0\">" +
            "<Container:Directory><rdf:Seq>" +
            "<rdf:li rdf:parseType=\"Resource\"><Container:Item Item:Semantic=\"Primary\" Item:Mime=\"image/jpeg\"/></rdf:li>" +
            "<rdf:li rdf:parseType=\"Resource\"><Container:Item Item:Semantic=\"GainMap\" Item:Mime=\"image/jpeg\" Item:Length=\"\(gainmap.count)\"/></rdf:li>" +
            "</rdf:Seq></Container:Directory></rdf:Description></rdf:RDF></x:xmpmeta>"
        ).utf8
        let xmpSeg = app1(Array(xmp))
        let isoSeg = app2(Array("urn:iso:std:iso:ts:21496:-1\u{0000}\u{0000}\u{0000}\u{0000}\u{0000}".utf8))

        var head: [UInt8] = [0xFF, 0xD8] + app0 + xmpSeg + isoSeg + mid
        let mpfPos = head.count + 8
        let mpfLen = 90
        let primarySize = head.count + mpfLen + tail.count
        let mpf = mpfSegment(primaryPartLen: primarySize, gainmapSize: gainmap.count, gainmapOffset: primarySize - mpfPos)
        head += mpf
        head += tail
        head += [UInt8](gainmap)
        _ = maxRec
        return Data(head)
    }

    private static func u16(_ b: inout [UInt8], _ o: Int, _ v: Int) {
        b[o] = UInt8((v >> 8) & 0xFF); b[o + 1] = UInt8(v & 0xFF)
    }

    private static func u32(_ b: inout [UInt8], _ o: Int, _ v: Int) {
        b[o] = UInt8((v >> 24) & 0xFF); b[o + 1] = UInt8((v >> 16) & 0xFF)
        b[o + 2] = UInt8((v >> 8) & 0xFF); b[o + 3] = UInt8(v & 0xFF)
    }

    private static func mpfSegment(primaryPartLen: Int, gainmapSize: Int, gainmapOffset: Int) -> [UInt8] {
        // TIFF 大端：sig(4) endian(4) IFD@8(count2 + 3×tag12 + next4) + MPEntry@50(32)
        var t = [UInt8](repeating: 0, count: 82)
        t[0] = UInt8(ascii: "M"); t[1] = UInt8(ascii: "M")
        t[2] = 0; t[3] = 42
        u32(&t, 4, 8)
        u16(&t, 8, 3)
        // B000 version "0100" 内联
        u16(&t, 10, 0xB000); u16(&t, 12, 7); u32(&t, 14, 4)
        t[18] = UInt8(ascii: "0"); t[19] = UInt8(ascii: "1")
        t[20] = UInt8(ascii: "0"); t[21] = UInt8(ascii: "0")
        // B001 numberOfImages = 2
        u16(&t, 22, 0xB001); u16(&t, 24, 4); u32(&t, 26, 1); u32(&t, 30, 2)
        // B002 MPEntry @50（UNDEFINED 32 字节）
        u16(&t, 34, 0xB002); u16(&t, 36, 7); u32(&t, 38, 32); u32(&t, 42, 50)
        u32(&t, 46, 0)             // next IFD
        // MPEntry @50：primary(attrs=JPEG+Primary, size, offset=0) + gainmap(attrs=0, size, offset=66)
        u32(&t, 50, 0x03000000)
        u32(&t, 54, primaryPartLen)
        u32(&t, 58, 0)
        u16(&t, 62, 0); u16(&t, 64, 0)
        u32(&t, 66, 0)
        u32(&t, 70, gainmapSize)
        u32(&t, 74, gainmapOffset)
        u16(&t, 78, 0); u16(&t, 80, 0)
        // MPEntry 数据在 TIFF 偏移 50，紧贴 MPF 头之后 → 增益图相对 TIFF 头偏移 = 66
        var seg: [UInt8] = [0xFF, 0xE2]
        let len = 2 + 4 + t.count
        seg += [UInt8((len >> 8) & 0xFF), UInt8(len & 0xFF)]
        seg += [UInt8]("MPF\u{0000}".utf8)
        seg += t
        return seg
    }
}
