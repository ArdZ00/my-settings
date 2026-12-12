@testable import ConversionKit
import ImageIO
import PDFKit
import XCTest

final class ImageConversionTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws { folder = try OutputNaming.scratchFolder() }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    /// Sol yarısı kırmızı, sağ yarısı mavi; isteğe bağlı EXIF yönü, açıklama ve tarih.
    private func makeImage(_ name: String, width: Int = 400, height: Int = 200, orientation: Int = 1,
                           dpi: Double? = nil, noisy: Bool = false) throws -> URL {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        if noisy {
            var rng = SystemRandomNumberGenerator()
            for _ in 0..<(width * height / 6) {
                ctx.setFillColor(CGColor(red: .random(in: 0...1, using: &rng), green: .random(in: 0...1, using: &rng),
                                         blue: .random(in: 0...1, using: &rng), alpha: 1))
                ctx.fill(CGRect(x: Int.random(in: 0..<width), y: Int.random(in: 0..<height), width: 2, height: 2))
            }
        }
        let url = folder.appendingPathComponent(name)
        let format = ImageFormat(url: url)!
        let dest = CGImageDestinationCreateWithURL(url as CFURL, format.typeIdentifier as CFString, 1, nil)!
        var props: [CFString: Any] = [
            kCGImagePropertyOrientation: orientation,
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2024:05:01 10:20:30"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFImageDescription: "Deneme açıklaması",
                                             kCGImagePropertyTIFFOrientation: orientation],
            kCGImageDestinationLossyCompressionQuality: 0.95,
        ]
        if let dpi { props[kCGImagePropertyDPIWidth] = dpi; props[kCGImagePropertyDPIHeight] = dpi }
        CGImageDestinationAddImage(dest, ctx.makeImage()!, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    private func properties(_ url: URL) -> [CFString: Any] {
        let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
        return CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
    }

    /// (x, y) pikselin rengi; y yukarıdan aşağı.
    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) {
        let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
        return (Int(p[0]), Int(p[1]), Int(p[2]))
    }

    func testFormatsAndTargets() {
        XCTAssertEqual(ImageFormat(fileExtension: "JPEG"), .jpg)
        XCTAssertEqual(ImageFormat(fileExtension: "tif"), .tiff)
        XCTAssertEqual(ImageFormat(fileExtension: ".heif"), .heic)
        XCTAssertNil(ImageFormat(fileExtension: "mp4"))
        XCTAssertEqual(ImageFormat.png.conversionTargets, ["jpg", "webp", "heic", "tiff", "avif", "bmp", "pdf"])
        XCTAssertEqual(ImageFormat.svg.conversionTargets.count, 8)
        XCTAssertEqual(ImageFormat.gif.conversionTargets, [])
    }

    func testEveryConversionProducesCorrectImage() throws {
        let sources = try ["jpg", "png", "heic", "tiff", "bmp", "avif"].map { try makeImage("kaynak.\($0)") }
        for source in sources {
            for target in ImageFormat(url: source)!.conversionTargets where target != "pdf" {
                if target == "webp", ToolLocator.find("ffmpeg") == nil { continue }
                let out = try ImageConversion.convert(source, to: target)
                XCTAssertEqual(out.pathExtension, target)
                let image = try ImageCodec.read(out)
                XCTAssertEqual([image.width, image.height], [400, 200], "\(source.lastPathComponent) → \(target)")
                let left = pixel(image, 50, 100), right = pixel(image, 350, 100)
                XCTAssertGreaterThan(left.r, 200, "\(source.lastPathComponent) → \(target)")
                XCTAssertGreaterThan(right.b, 200, "\(source.lastPathComponent) → \(target)")
                try FileManager.default.removeItem(at: out)
            }
        }
    }

    func testOrientationIsAppliedAndMetadataKept() throws {
        // Yön 6: görsel 90° saat yönünde döndürülmüş gösterilir → 200×400 olmalı.
        let source = try makeImage("telefon.jpg", orientation: 6)
        let out = try ImageConversion.convert(source, to: "png")
        let image = try ImageCodec.read(out)
        XCTAssertEqual([image.width, image.height], [200, 400])
        // Döndürmede sol (kırmızı) yarı üste gelir.
        XCTAssertGreaterThan(pixel(image, 100, 50).r, 200)
        XCTAssertGreaterThan(pixel(image, 100, 350).b, 200)
        let p = properties(out)
        XCTAssertEqual((p[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1, 1)
        let tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        XCTAssertEqual(tiff?[kCGImagePropertyTIFFImageDescription] as? String, "Deneme açıklaması")

        let heic = try ImageConversion.convert(source, to: "heic")
        let exif = properties(heic)[kCGImagePropertyExifDictionary] as? [CFString: Any]
        XCTAssertEqual(exif?[kCGImagePropertyExifDateTimeOriginal] as? String, "2024:05:01 10:20:30")
        let stripped = try ImageConversion.convert(source, to: "tiff", keepMetadata: false)
        XCTAssertNil((properties(stripped)[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal])
    }

    func testWebPKeepsMetadataThroughExifTool() throws {
        try XCTSkipIf(ToolLocator.find("ffmpeg") == nil, "ffmpeg yok")
        let out = try ImageConversion.convert(try makeImage("foto.jpg"), to: "webp")
        let exif = properties(out)[kCGImagePropertyExifDictionary] as? [CFString: Any]
        XCTAssertEqual(exif?[kCGImagePropertyExifDateTimeOriginal] as? String, "2024:05:01 10:20:30")
    }

    func testSVGIsRasterizedAtItsOwnSize() throws {
        let svg = folder.appendingPathComponent("logo.svg")
        try ##"<svg xmlns="http://www.w3.org/2000/svg" width="120" height="80"><rect width="60" height="80" fill="#ff0000"/><rect x="60" width="60" height="80" fill="#0000ff"/></svg>"##
            .write(to: svg, atomically: true, encoding: .utf8)
        let out = try ImageConversion.convert(svg, to: "png")
        let image = try ImageCodec.read(out)
        XCTAssertEqual([image.width, image.height], [120, 80])
        XCTAssertGreaterThan(pixel(image, 20, 40).r, 200)
        XCTAssertGreaterThan(pixel(image, 100, 40).b, 200)
    }

    func testOriginalIsNeverOverwritten() throws {
        let source = try makeImage("ayni.png")
        let existing = folder.appendingPathComponent("ayni.jpg")
        try Data("dokunma".utf8).write(to: existing)
        let out = try ImageConversion.convert(source, to: "jpg")
        XCTAssertEqual(out.lastPathComponent, "ayni 2.jpg")
        XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "dokunma")
        XCTAssertThrowsError(try ImageConversion.convert(source, to: "mp4"))
    }

    func testImagePDFUsesPhysicalSize() throws {
        let a = try makeImage("a.png", width: 600, height: 300, dpi: 144)   // 144 DPI → 300×150 pt
        let b = try makeImage("b.jpg", width: 200, height: 100)             // DPI yok → 200×100 pt
        let pdf = try ImagePDF.make(from: [a, b], to: folder.appendingPathComponent("a.pdf"))
        let document = try XCTUnwrap(PDFDocument(url: pdf))
        XCTAssertEqual(document.pageCount, 2)
        let first = document.page(at: 0)!.bounds(for: .mediaBox).size
        XCTAssertEqual(first.width, 300, accuracy: 0.5); XCTAssertEqual(first.height, 150, accuracy: 0.5)
        let second = document.page(at: 1)!.bounds(for: .mediaBox).size
        XCTAssertEqual(second.width, 200, accuracy: 0.5)
        let single = try ImageConversion.convert(b, to: "pdf")
        XCTAssertEqual(PDFDocument(url: single)?.pageCount, 1)
    }

    func testShrinkReachesTarget() throws {
        let source = try makeImage("buyuk.jpg", width: 1600, height: 1200, noisy: true)
        let originalSize = ImageShrinker.fileSize(source)
        let target = originalSize / 4
        let result = try ImageShrinker.shrink(source, quality: 0.9, targetBytes: target)
        XCTAssertEqual(result.output.lastPathComponent, "buyuk - Compressed.jpg")
        XCTAssertLessThanOrEqual(ImageShrinker.fileSize(result.output), target)
        XCTAssertGreaterThan(ImageShrinker.fileSize(result.output), 0)

        // Kayıpsız PNG: hedefe çözünürlük küçültülerek inilir.
        let png = try makeImage("ekran.png", width: 1200, height: 900, noisy: true)
        let pngTarget = ImageShrinker.fileSize(png) / 3
        let small = try ImageShrinker.shrink(png, quality: 0.8, targetBytes: pngTarget)
        XCTAssertEqual(small.output.pathExtension, "png")
        XCTAssertLessThanOrEqual(ImageShrinker.fileSize(small.output), pngTarget)
        XCTAssertLessThan(small.width, 1200)
    }

    func testShrinkWithoutTargetNeverGrowsFile() throws {
        let source = try makeImage("zaten.jpg", width: 800, height: 600)
        let result = try ImageShrinker.shrink(source, quality: 1.0, targetBytes: nil)
        XCTAssertLessThanOrEqual(ImageShrinker.fileSize(result.output), ImageShrinker.fileSize(source))
        XCTAssertThrowsError(try ImageShrinker.shrink(source, quality: 0.5, targetBytes: 0))
        XCTAssertThrowsError(try ImageShrinker.shrink(source, quality: 0.5, targetBytes: 50)) // ulaşılamaz
    }

    func testCancelledConversionLeavesNothing() throws {
        let source = try makeImage("iptal.png")
        let flag = CancellationFlag(); flag.raise()
        XCTAssertThrowsError(try ImageConversion.convert(source, to: "jpg", cancel: flag))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["iptal.png"])
    }
}
