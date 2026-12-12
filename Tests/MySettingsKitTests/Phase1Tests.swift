import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import XCTest
@testable import MySettingsKit

/// Geçici klasör + gerçek test görselleri.
class FileTestCase: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("mysettings-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    @discardableResult
    func touch(_ name: String, _ text: String = "x") throws -> URL {
        let url = dir.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    /// Gürültülü (iyi sıkışmayan) bir fotoğraf benzeri görsel.
    @discardableResult
    func makeImage(_ name: String, width: Int, height: Int, type: String = "public.jpeg", quality: Double = 1) throws -> URL {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        var generator = SystemRandomNumberGenerator()
        for y in stride(from: 0, to: height, by: 4) {
            for x in stride(from: 0, to: width, by: 4) {
                ctx.setFillColor(red: CGFloat(x) / CGFloat(width), green: CGFloat(y) / CGFloat(height),
                                 blue: CGFloat(Double.random(in: 0...1, using: &generator)), alpha: 1)
                ctx.fill(CGRect(x: x, y: y, width: 4, height: 4))
            }
        }
        let url = dir.appendingPathComponent(name)
        let dest = CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }
}

final class BatchRenameTests: FileTestCase {
    func testNumberingFindReplaceAndExtension() throws {
        let a = try touch("Tatil Foto.JPG"), b = try touch("tatil foto.png")
        var rules = RenameRules()
        rules.find = "tatil"; rules.replace = "Yaz"
        rules.numbering = true; rules.numberStart = 1; rules.numberDigits = 3; rules.numberSeparator = "_"
        let plan = BatchRenamer.plan([a, b], rules: rules)
        XCTAssertEqual(plan.map(\.newName), ["Yaz Foto_001.JPG", "Yaz foto_002.png"])
        XCTAssertTrue(plan.allSatisfy { $0.problem == nil })

        rules.changeExtension = true; rules.newExtension = ".jpeg"
        XCTAssertEqual(BatchRenamer.plan([a], rules: rules).first?.newName, "Yaz Foto_001.jpeg")
    }

    func testTurkishCharactersAndCaseSensitivity() throws {
        let a = try touch("Şehir ışıkları.txt")
        var rules = RenameRules()
        rules.find = "ışık"; rules.replace = "Ğ"
        XCTAssertEqual(BatchRenamer.plan([a], rules: rules).first?.newName, "Şehir Ğları.txt")
        rules.find = "ŞEHİR"; rules.caseSensitive = true
        XCTAssertEqual(BatchRenamer.plan([a], rules: rules).first?.newName, "Şehir ışıkları.txt")
    }

    func testDateStampUsesFixedNow() throws {
        let a = try touch("rapor.pdf")
        var rules = RenameRules()
        rules.dateStamp = true; rules.dateSource = .now; rules.dateFormat = "yyyy-MM-dd"; rules.datePosition = .prefix
        let now = ISO8601DateFormatter().date(from: "2026-12-06T10:00:00Z")!
        XCTAssertEqual(BatchRenamer.plan([a], rules: rules, now: now).first?.newName, "2026-12-06 rapor.pdf")
    }

    func testDetectsConflicts() throws {
        let a = try touch("a.txt"), b = try touch("b.txt")
        try touch("taken.txt")
        var rules = RenameRules()
        rules.find = "a"; rules.replace = "taken"
        XCTAssertEqual(BatchRenamer.plan([a], rules: rules).first?.problem, .existsOnDisk)

        rules.find = "b"; rules.replace = "a"   // b → a.txt, a kalır a.txt
        let plan = BatchRenamer.plan([a, b], rules: rules)
        XCTAssertEqual(plan.map(\.problem), [.duplicateInBatch, .duplicateInBatch])

        rules.find = "a"; rules.replace = "x/y"
        XCTAssertEqual(BatchRenamer.plan([a], rules: rules).first?.problem, .invalidCharacters)
        XCTAssertThrowsError(try BatchRenamer.apply(BatchRenamer.plan([a], rules: rules)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: a.path))
    }

    func testApplySwapAndUndo() throws {
        let a = try touch("bir.txt", "BIR"), b = try touch("iki.txt", "IKI")
        // A↔B takası: tek seferde çakışırdı; iki aşamalı uygulama çözmeli.
        let items = [RenameItem(source: a, newName: "iki.txt", problem: nil),
                     RenameItem(source: b, newName: "bir.txt", problem: nil)]
        let ops = try BatchRenamer.apply(items)
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("iki.txt"), encoding: .utf8), "BIR")
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("bir.txt"), encoding: .utf8), "IKI")

        try BatchRenamer.undo(ops)
        XCTAssertEqual(try String(contentsOf: a, encoding: .utf8), "BIR")
        XCTAssertEqual(try String(contentsOf: b, encoding: .utf8), "IKI")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(".mysettings") }
        XCTAssertEqual(leftovers, [])
    }
}

final class ImageToolTests: FileTestCase {
    func testTargetSizeMath() {
        var s = ResizeSettings()
        s.width = 1920; s.height = 1080; s.keepAspectRatio = true
        XCTAssertTrue(ImageResizer.targetSize(original: 4000, 3000, settings: s) == (1440, 1080))
        s.keepAspectRatio = false
        XCTAssertTrue(ImageResizer.targetSize(original: 4000, 3000, settings: s) == (1920, 1080))
        s.height = nil
        XCTAssertTrue(ImageResizer.targetSize(original: 4000, 3000, settings: s) == (1920, 1440))
        // Büyütme kapalı: küçük görsel aynı kalır.
        s.width = 1920; s.height = 1080; s.keepAspectRatio = true; s.allowUpscale = false
        XCTAssertTrue(ImageResizer.targetSize(original: 800, 600, settings: s) == (800, 600))
        s.allowUpscale = true
        XCTAssertTrue(ImageResizer.targetSize(original: 800, 600, settings: s) == (1440, 1080))
        s.mode = .percent; s.percent = 25
        XCTAssertTrue(ImageResizer.targetSize(original: 4000, 3000, settings: s) == (1000, 750))
    }

    func testResizeWritesNewFileAndKeepsOriginal() throws {
        let input = try makeImage("foto.jpg", width: 1600, height: 1200)
        let before = ImageFiles.fileSize(input)
        var s = ResizeSettings(); s.width = 800; s.height = 800
        let result = try ImageResizer.resize(input, settings: s)
        XCTAssertTrue(ImageFiles.pixelSize(result.output)! == (800, 600))
        XCTAssertEqual(result.output.lastPathComponent, "foto - 800x600.jpg")
        XCTAssertEqual(ImageFiles.fileSize(input), before, "orijinal değişmemeli")

        s.outputFormat = "png"
        let png = try ImageResizer.resize(input, settings: s)
        XCTAssertEqual(png.output.pathExtension, "png")
        XCTAssertTrue(ImageFiles.pixelSize(png.output)! == (800, 600))
    }

    func testResizeHEICAndWEBP() throws {
        let input = try makeImage("foto.heic", width: 1000, height: 500, type: "public.heic")
        var s = ResizeSettings(); s.mode = .percent; s.percent = 50
        XCTAssertTrue(ImageFiles.pixelSize(try ImageResizer.resize(input, settings: s).output)! == (500, 250))
        s.outputFormat = "webp"
        let webp = try ImageResizer.resize(input, settings: s)
        XCTAssertEqual(webp.output.pathExtension, "webp")
        XCTAssertGreaterThan(webp.newBytes, 0)
    }

    func testCompressionByQualityAndTarget() throws {
        let input = try makeImage("buyuk.jpg", width: 1600, height: 1200, quality: 1)
        let quality = try ImageCompressor.compress(input, settings: .init(quality: 0.4))
        XCTAssertLessThan(quality.newBytes, quality.originalBytes)
        XCTAssertGreaterThan(quality.savedFraction, 0.2)

        let target: Int64 = 120_000
        let targeted = try ImageCompressor.compress(input, settings: .init(quality: 0.9, targetBytes: target))
        XCTAssertLessThanOrEqual(targeted.newBytes, target)
        XCTAssertNotEqual(targeted.output, quality.output, "ikinci çıktı ilkinin üzerine yazmamalı")
    }

    func testPNGTargetShrinksResolution() throws {
        let input = try makeImage("ekran.png", width: 1200, height: 900, type: "public.png")
        let original = ImageFiles.fileSize(input)
        let result = try ImageCompressor.compress(input, settings: .init(quality: 0.8, targetBytes: original / 3))
        XCTAssertLessThanOrEqual(result.newBytes, original / 3)
        XCTAssertEqual(result.output.pathExtension, "png")
        XCTAssertLessThan(result.newSize!.width, 1200)
    }
}

final class FileInspectorTests: FileTestCase {
    func testImageAndGeneralSections() async throws {
        let input = try makeImage("bilgi.jpg", width: 640, height: 480)
        let report = await FileInspector.inspect(input)
        let general = try XCTUnwrap(report.sections.first { $0.title == "Genel" })
        XCTAssertTrue(general.rows.contains { $0.key == "Boyut" })
        XCTAssertTrue(general.rows.contains { $0.key == "Konum" && $0.value == dir.path })
        let image = try XCTUnwrap(report.sections.first { $0.title == "Görsel" })
        XCTAssertTrue(image.rows.contains(InfoRow("Çözünürlük", "640 × 480 piksel")))
    }

    func testPDFSection() async throws {
        let url = dir.appendingPathComponent("belge.pdf")
        let doc = PDFDocument()
        doc.insert(PDFPage(), at: 0); doc.insert(PDFPage(), at: 1)
        XCTAssertTrue(doc.write(to: url))
        let report = await FileInspector.inspect(url)
        let pdf = try XCTUnwrap(report.sections.first { $0.title == "PDF" })
        XCTAssertTrue(pdf.rows.contains(InfoRow("Sayfa sayısı", "2")))
    }

    func testExifToolMetadata() throws {
        let exiftool = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/Tools/ExifTool/exiftool")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: exiftool.path))
        let input = try makeImage("meta.jpg", width: 100, height: 80)
        let rows = try FileInspector.metadata(input, exiftool: exiftool)
        XCTAssertTrue(rows.contains { $0.key.hasSuffix(":ImageWidth") && $0.value == "100" })
    }
}
