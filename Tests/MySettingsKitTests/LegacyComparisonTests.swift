// Eski motor (NashiCore) ile yeni motorun (ConversionKit) aynı girdilerden eşdeğer sonuç
// verdiğini doğrular. NashiCore kaldırıldığında (aşama 6) bu dosya da silinir.
@testable import ConversionKit
import ImageIO
import NashiCore
import XCTest

final class LegacyComparisonTests: XCTestCase {
    private var folder: URL!
    override func setUpWithError() throws {
        folder = try OutputNaming.scratchFolder()
        // Eski motor, paketlenmemiş test ortamında ExifTool'u bu değişkenle bulur.
        let exiftool = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/Tools/ExifTool/exiftool")
        setenv("NASHI_EXIFTOOL", exiftool.path, 0)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    /// Gradyanlı, yönlü, meta verili örnek görsel.
    private func sample(_ name: String, orientation: Int) throws -> URL {
        let w = 300, h = 160
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for x in 0..<w {
            ctx.setFillColor(CGColor(red: Double(x) / Double(w), green: 0.4, blue: 1 - Double(x) / Double(w), alpha: 1))
            ctx.fill(CGRect(x: x, y: 0, width: 1, height: h / 2))
        }
        ctx.setFillColor(CGColor(red: 0.1, green: 0.8, blue: 0.2, alpha: 1))
        ctx.fill(CGRect(x: 0, y: h / 2, width: w, height: h - h / 2))
        let url = folder.appendingPathComponent(name)
        let dest = CGImageDestinationCreateWithURL(url as CFURL, ImageFormat(url: url)!.typeIdentifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, [
            kCGImagePropertyOrientation: orientation,
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2023:07:15 08:00:00"],
            kCGImageDestinationLossyCompressionQuality: 0.95,
        ] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    private func rgba(_ image: CGImage) -> [UInt8] {
        let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                            bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Array(UnsafeBufferPointer(start: ctx.data!.assumingMemoryBound(to: UInt8.self), count: image.width * image.height * 4))
    }

    private func dateOriginal(_ url: URL) -> String? {
        let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
        let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        return (p?[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal] as? String
    }

    func testImageConversionsMatchOldEngine() throws {
        var targets = ["png", "jpg", "heic", "tiff", "bmp", "avif"]
        if ToolLocator.find("ffmpeg") != nil { targets.append("webp") }
        for (name, orientation) in [("duz.jpg", 1), ("dik.jpg", 6), ("ayna.png", 2), ("ters.heic", 3)] {
            let input = try sample(name, orientation: orientation)
            for target in targets where target != input.pathExtension {
                let oldDir = folder.appendingPathComponent("eski-\(name)-\(target)")
                let newDir = folder.appendingPathComponent("yeni-\(name)-\(target)")
                try FileManager.default.createDirectory(at: oldDir, withIntermediateDirectories: true)
                try FileManager.default.createDirectory(at: newDir, withIntermediateDirectories: true)
                var options = OperationOptions(); options.outputDirectory = oldDir
                let old = try XCTUnwrap(try ImageEngine.convert(input, to: target, options: options, token: .init()).first)
                let new = try ImageConversion.convert(input, to: target, in: newDir)
                let label = "\(name) → \(target)"
                XCTAssertEqual(old.lastPathComponent, new.lastPathComponent, label)

                let a = try ImageCodec.read(old), b = try ImageCodec.read(new)
                XCTAssertEqual([a.width, a.height], [b.width, b.height], label)
                let pa = rgba(a), pb = rgba(b)
                var total = 0
                for i in stride(from: 0, to: pa.count, by: 4) {
                    total += abs(Int(pa[i]) - Int(pb[i])) + abs(Int(pa[i + 1]) - Int(pb[i + 1])) + abs(Int(pa[i + 2]) - Int(pb[i + 2]))
                }
                let meanError = Double(total) / Double(pa.count / 4 * 3)
                XCTAssertLessThan(meanError, 4, "\(label): ortalama renk farkı \(meanError)")
                if target != "bmp" {
                    XCTAssertEqual(dateOriginal(old), dateOriginal(new), "\(label) meta veri")
                }
            }
        }
    }

    func testImagePDFMatchesOldEngine() throws {
        let input = try sample("sayfa.png", orientation: 1)
        var options = OperationOptions(); options.outputDirectory = folder.appendingPathComponent("eski")
        try FileManager.default.createDirectory(at: options.outputDirectory!, withIntermediateDirectories: true)
        let old = try XCTUnwrap(try ImageEngine.convert(input, to: "pdf", options: options, token: .init()).first)
        let new = try ImageConversion.convert(input, to: "pdf")
        let oldBox = CGPDFDocument(old as CFURL)!.page(at: 1)!.getBoxRect(.mediaBox)
        let newBox = CGPDFDocument(new as CFURL)!.page(at: 1)!.getBoxRect(.mediaBox)
        XCTAssertEqual(oldBox.width, newBox.width, accuracy: 1)
        XCTAssertEqual(oldBox.height, newBox.height, accuracy: 1)
    }
}
