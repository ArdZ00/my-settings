import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import CPDFium
import NashiCore

public struct PDFCompressionSettings: Hashable, Sendable {
    /// JPEG kalitesi (0.1…1).
    public var quality: Double
    /// Bu çözünürlüğün üzerindeki görseller küçültülür.
    public var maxDPI: Double
    public init(quality: Double = 0.6, maxDPI: Double = 150) { self.quality = quality; self.maxDPI = maxDPI }

    public static let presets: [(name: String, settings: PDFCompressionSettings)] = [
        ("Ekran (küçük dosya)", PDFCompressionSettings(quality: 0.5, maxDPI: 110)),
        ("E-posta (dengeli)", PDFCompressionSettings(quality: 0.65, maxDPI: 150)),
        ("Baskı (yüksek kalite)", PDFCompressionSettings(quality: 0.8, maxDPI: 250)),
    ]
}

public struct PDFCompressionReport: Sendable {
    public var recompressed = 0
    public var skipped = 0
    public var imageBytesBefore = 0
    public var imageBytesAfter = 0
}

/// FPDF_FILEACCESS için bellek okuyucu.
private final class MemoryReader {
    let data: Data
    init(_ data: Data) { self.data = data }
}

extension PDFiumDocument {
    /// Belgedeki görselleri yeniden JPEG olarak kodlar ve gerekirse küçültür. Yalnızca daha küçük
    /// sonuç veren görseller değiştirilir; saydam görsellere dokunulmaz. Metin ve vektörler değişmez.
    public func recompressImages(_ settings: PDFCompressionSettings, token: CancellationToken,
                                 progress: (Double) -> Void) throws -> PDFCompressionReport {
        var report = PDFCompressionReport()
        let count = pageCount
        for index in 0..<count {
            if token.isCancelled { throw PDFEditError.cancelled }
            try withPage(index, generate: true) { page in
                for (object, bounds) in Self.images(on: page) {
                    if token.isCancelled { throw PDFEditError.cancelled }
                    if recompress(object, bounds: bounds, page: page, settings: settings, report: &report) {
                        report.recompressed += 1
                    } else {
                        report.skipped += 1
                    }
                }
            }
            progress(Double(index + 1) / Double(max(1, count)))
        }
        return report
    }

    /// Sayfadaki tüm görseller (form XObject içindekiler dahil) ve sayfadaki kutuları.
    static func images(on page: FPDF_PAGE) -> [(FPDF_PAGEOBJECT, CGRect)] {
        var result: [(FPDF_PAGEOBJECT, CGRect)] = []
        func visit(_ object: FPDF_PAGEOBJECT, _ transform: CGAffineTransform) {
            switch FPDFPageObj_GetType(object) {
            case FPDF_PAGEOBJ_IMAGE:
                if let b = objectBounds(object) { result.append((object, b.applying(transform))) }
            case FPDF_PAGEOBJ_FORM:
                let m = objectMatrix(object)
                let t = CGAffineTransform(a: CGFloat(m.a), b: CGFloat(m.b), c: CGFloat(m.c), d: CGFloat(m.d),
                                          tx: CGFloat(m.e), ty: CGFloat(m.f)).concatenating(transform)
                for i in 0..<Int(FPDFFormObj_CountObjects(object)) {
                    if let child = FPDFFormObj_GetObject(object, UInt(i)) { visit(child, t) }
                }
            default: break
            }
        }
        for i in 0..<Int(FPDFPage_CountObjects(page)) {
            if let o = FPDFPage_GetObject(page, Int32(i)) { visit(o, .identity) }
        }
        return result
    }

    private func recompress(_ object: FPDF_PAGEOBJECT, bounds: CGRect, page: FPDF_PAGE,
                            settings: PDFCompressionSettings, report: inout PDFCompressionReport) -> Bool {
        guard FPDFPageObj_HasTransparency(object) == 0 else { return false }
        let rawSize = Int(FPDFImageObj_GetImageDataRaw(object, nil, 0))
        guard rawSize > 8 * 1024, let bitmap = FPDFImageObj_GetBitmap(object) else { return false }
        defer { FPDFBitmap_Destroy(bitmap) }
        let w = Int(FPDFBitmap_GetWidth(bitmap)), h = Int(FPDFBitmap_GetHeight(bitmap))
        guard w > 1, h > 1, let source = Self.cgImage(bitmap) else { return false }

        // Ekrandaki boyuta göre DPI; sınırı aşıyorsa küçült.
        let inches = max(bounds.width, bounds.height) / 72
        let dpi = inches > 0 ? Double(max(w, h)) / Double(inches) : settings.maxDPI
        let scale = min(1, settings.maxDPI / max(dpi, 1))
        let tw = max(1, Int((Double(w) * scale).rounded())), th = max(1, Int((Double(h) * scale).rounded()))
        var image = source
        if tw < w {
            guard let ctx = CGContext(data: nil, width: tw, height: th, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(source, in: CGRect(x: 0, y: 0, width: tw, height: th))
            guard let scaled = ctx.makeImage() else { return false }
            image = scaled
        }
        let jpeg = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: settings.quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest), jpeg.length < Int(Double(rawSize) * 0.9) else { return false }

        let reader = MemoryReader(jpeg as Data)
        let unmanaged = Unmanaged.passRetained(reader)
        defer { unmanaged.release() }
        var access = FPDF_FILEACCESS()
        access.m_FileLen = UInt(jpeg.length)
        access.m_Param = unmanaged.toOpaque()
        access.m_GetBlock = { param, position, buffer, size in
            guard let param, let buffer else { return 0 }
            let data = Unmanaged<MemoryReader>.fromOpaque(param).takeUnretainedValue().data
            let start = Int(position), end = start + Int(size)
            guard end <= data.count else { return 0 }
            data.copyBytes(to: buffer, from: start..<end)
            return 1
        }
        var pageRef: FPDF_PAGE? = page
        guard FPDFImageObj_LoadJpegFileInline(&pageRef, 1, object, &access) != 0 else { return false }
        report.imageBytesBefore += rawSize
        report.imageBytesAfter += jpeg.length
        return true
    }

    static func cgImage(_ bitmap: FPDF_BITMAP) -> CGImage? {
        let w = Int(FPDFBitmap_GetWidth(bitmap)), h = Int(FPDFBitmap_GetHeight(bitmap))
        let stride = Int(FPDFBitmap_GetStride(bitmap))
        guard let buffer = FPDFBitmap_GetBuffer(bitmap) else { return nil }
        let data = Data(bytes: buffer, count: stride * h)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        switch FPDFBitmap_GetFormat(bitmap) {
        case Int32(FPDFBitmap_Gray):
            return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: stride,
                           space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                           provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        case Int32(FPDFBitmap_BGR):
            // 24 bit BGR'yi 32 bit'e çevir.
            var out = Data(count: w * h * 4)
            out.withUnsafeMutableBytes { dst in
                let d = dst.bindMemory(to: UInt8.self).baseAddress!
                let s = buffer.assumingMemoryBound(to: UInt8.self)
                for y in 0..<h {
                    for x in 0..<w {
                        let p = s + y * stride + x * 3, q = d + (y * w + x) * 4
                        q[0] = p[2]; q[1] = p[1]; q[2] = p[0]; q[3] = 255
                    }
                }
            }
            guard let p2 = CGDataProvider(data: out as CFData) else { return nil }
            return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                           space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                           provider: p2, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        case Int32(FPDFBitmap_BGRx), Int32(FPDFBitmap_BGRA):
            return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: stride,
                           space: CGColorSpaceCreateDeviceRGB(),
                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                           provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        default:
            return nil
        }
    }
}
