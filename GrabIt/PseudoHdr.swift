import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers

/// 伪 HDR：SDR JPEG → ISO 21496-1 / UltraHDR 增益图 JPEG（iOS 18+ / 安卓 14+ 相册原生 HDR 显示）。
/// 结构按 google/libultrahdr JpegR 布局逐字节对齐。仅用于明确为 HDR 的笔记。
enum PseudoHdr {
    static let strength = 4.0
    private static let offset = 1.0 / 64.0

    private static func srgbToLinear(_ c: Double) -> Double {
        let v = c / 255.0
        return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }

    private static func smoothstep(_ e0: Double, _ e1: Double, _ x: Double) -> Double {
        let t = min(max((x - e0) / (e1 - e0), 0.0), 1.0)
        return t * t * (3.0 - 2.0 * t)
    }

    /// SDR JPEG 数据 → UltraHDR JPEG 数据
    static func makeUltraHDR(jpegData: Data) throws -> Data {
        guard let imgSrc = CGImageSourceCreateWithData(jpegData as CFData, nil),
              let cg = CGImageSourceCreateImageAtIndex(imgSrc, 0, nil) else {
            throw GrabError.badResponse("HDR 图片解码失败")
        }
        let w = cg.width
        let h = cg.height
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: &rgba, width: w, height: h, bitsPerComponent: 8,
                            bytesPerRow: w * 4, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))

        // 增益图计算（1/2 分辨率）
        let gw = w / 2
        let gh = h / 2
        var gm = [Double](repeating: 0, count: gw * gh)
        var maxRec = 0.05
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
                gm[gy * gw + gx] = (rec / maxRec * 255 + 0.5).rounded()
            }
        }

        // 增益图 JPEG（灰度）
        var gctx = CGContext(data: &gm, width: gw, height: gh, bitsPerComponent: 8,
                             bytesPerRow: gw, space: CGColorSpaceCreateDeviceGray(),
                             bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        let gCG = gctx.makeImage()!
        let gbuf = NSMutableData()
        guard let gdst = CGImageDestinationCreateWithData(gbuf, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw GrabError.badResponse("HDR 增益图编码失败")
        }
        CGImageDestinationAddImage(gdst, gCG, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
        guard CGImageDestinationFinalize(gdst) else { throw GrabError.badResponse("HDR 增益图写入失败") }
        let gainmap = gbuf as Data

        // 主图 JPEG
        let pbuf = NSMutableData()
        guard let pdst = CGImageDestinationCreateWithData(pbuf, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw GrabError.badResponse("HDR 主图编码失败")
        }
        CGImageDestinationAddImage(pdst, cg, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        guard CGImageDestinationFinalize(pdst) else { throw GrabError.badResponse("HDR 主图写入失败") }
        let primary = pbuf as Data

        return assemble(primary: primary, gainmap: gainmap, maxRec: maxRec)
    }

    private static func u16(_ b: inout [UInt8], _ o: Int, _ v: Int) {
        b[o] = UInt8((v >> 8) & 0xFF); b[o + 1] = UInt8(v & 0xFF)
    }

    private static func u32(_ b: inout [UInt8], _ o: Int, Int32 v: Int32) {
        b[o] = UInt8((Int32(v) >> 24) & 0xFF); b[o + 1] = UInt8((Int32(v) >> 16) & 0xFF)
        b[o + 2] = UInt8((Int32(v) >> 8) & 0xFF); b[o + 3] = UInt8(Int32(v) & 0xFF)
    }

    private static func u32(_ b: inout [UInt8], _ o: Int, _ v: Int) {
        b[o] = UInt8((v >> 24) & 0xFF); b[o + 1] = UInt8((v >> 16) & 0xFF)
        b[o + 2] = UInt8((v >> 8) & 0xFF); b[o + 3] = UInt8(v & 0xFF)
    }

    /// 组装：主图 JPEG（SOI..EOI）+ 增益图 JPEG，按 libultrahdr JpegR 布局插入元数据段
    static func assemble(primary: Data, gainmap: Data, maxRec: Double) -> Data {
        let maxRecTxt = String(format: "%.6f", maxRec)
        // 段拆分：SOI 后先取 APP0 JFIF，其余到 SOS 前为中段，SOS..EOI 为尾部
        let b = [UInt8](primary)
        var insertAt = 2
        if b.count > 6, b[2] == 0xFF, b[3] == 0xE0 {
            let app0Len = (Int(b[4]) << 8) | Int(b[5])
            insertAt = 4 + app0Len
        }
        var sos = -1
        var scan = insertAt
        while scan + 4 < b.count {
            if b[scan] != 0xFF { scan += 1; continue }
            let marker = b[scan + 1]
            if marker == 0xD9 || marker == 0xDA { sos = scan; break }
            if marker == 0x01 || (0xD0...0xD7).contains(marker) { scan += 2; continue }
            let len = (Int(b[scan + 2]) << 8) | Int(b[scan + 3])
            scan += 2 + len
        }
        guard sos > 0 else { return primary }

        let params =
            "hdrgm:Version=\"1.0\" " +
            "hdrgm:GainMapMin=\"0\" " +
            "hdrgm:GainMapMax=\"\(maxRecTxt)\" " +
            "hdrgm:Gamma=\"1\" " +
            "hdrgm:OffsetSDR=\"0.015625\" " +
            "hdrgm:OffsetHDR=\"0.015625\" " +
            "hdrgm:HDRCapacityMin=\"0\" " +
            "hdrgm:HDRCapacityMax=\"\(maxRecTxt)\" " +
            "hdrgm:BaseRenditionIsHDR=\"False\" "
        let xmp =
            "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\" x:xmptk=\"Adobe XMP Core 5.1.2\">" +
            "<rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\">" +
            "<rdf:Description rdf:about=\"\" " + params + ">" +
            "<Container:Directory><rdf:Seq>" +
            "<rdf:li rdf:parseType=\"Resource\"><Container:Item Item:Mime=\"image/jpeg\" Item:Semantic=\"Primary\" Item:Length=\"0\" Item:Padding=\"0\"/></rdf:li>" +
            "<rdf:li rdf:parseType=\"Resource\"><Container:Item Item:Mime=\"image/jpeg\" Item:Semantic=\"GainMap\" Item:Length=\"\(gainmap.count)\"/></rdf:li>" +
            "</rdf:Seq></Container:Directory></rdf:Description></rdf:RDF></x:xmpmeta>"
        var xmpSeg: [UInt8] = [0xFF, 0xE1]
        let ns = Array("http://ns.adobe.com/xap/1.0/\u{0000}".utf8)
        let len = 2 + ns.count + xmp.utf8.count
        xmpSeg += [UInt8((len >> 8) & 0xFF), UInt8(len & 0xFF)] + ns + Array(xmp.utf8)
        let isoSeg: [UInt8] = [0xFF, 0xE2] + {
            var p = Array("urn:iso:std:iso:ts:21496:-1".utf8) + [0, 0, 0, 0]
            return [UInt8((p.count + 2) >> 8), UInt8((p.count + 2) & 0xFF)] + p
        }()
        let mpf = mpfSegment(primaryPartLen: b.count + xmpSeg.count + isoSeg.count + 74, gainmapSize: gainmap.count)

        var out: [UInt8] = []
        out += Array(b[0..<insertAt])          // SOI + APP0
        out += xmpSeg
        out += isoSeg
        out += mpf
        out += Array(b[insertAt...])           // DQT/SOF/DHT + SOS..EOI
        out += [UInt8](gainmap)
        return Data(out)
    }

    private static func mpfSegment(primaryPartLen: Int, gainmapSize: Int) -> [UInt8] {
        var t: [UInt8] = Array("MM\u{0000}*".utf8)
        t += [0, 0, 0, 8]                      // first IFD at +8
        t += [0, 3]                            // 3 tags
        t += [0xB0, 0x00, 0, 7, 0, 0, 0, 4] + Array("0100".utf8)   // version 0100
        t += [0xB0, 0x01, 0, 4, 0, 0, 0, 1]    // numberOfImages = 1
        t += [0xB0, 0x02, 0, 7, 0, 0, 0, 32, 0, 0, 0, 50]  // MPEntry @50
        t += [0, 0, 0, 0]                      // next IFD
        // MPEntry @50: attrs=0x030000, size, offset=0, dep=0
        t += [0x03, 0, 0, 0]
        let size = primaryPartLen
        t += [UInt8((size >> 24) & 0xFF), UInt8((size >> 16) & 0xFF), UInt8((size >> 8) & 0xFF), UInt8(size & 0xFF)]
        t += [0, 0, 0, 0]
        t += [0, 0, 0, 0]
        return [UInt8]("MPF\u{0000}".utf8) + t
    }
}
