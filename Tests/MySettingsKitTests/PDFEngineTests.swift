import ConversionKit
import XCTest
import PDFKit
import AppKit
@testable import MySettingsKit

/// Elle yazılmış, sıkıştırılmamış basit PDF (Helvetica, WinAnsi). Ham baytlarda
/// metin aranabildiği için "silinen metin dosyada kaldı mı?" sorusunu test edebiliriz.
enum SamplePDF {
    static func make(lines: [(String, Double, Double, Double)] = [
        ("Merhaba Dunya", 24, 72, 700),
        ("Hesap: GIZLI-12345 sonu", 14, 72, 650),
    ]) -> Data {
        var content = ""
        for (text, size, x, y) in lines {
            content += "BT /F1 \(Int(size)) Tf \(Int(x)) \(Int(y)) Td (\(text)) Tj ET\n"
        }
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)endstream",
        ]
        var pdf = "%PDF-1.4\n"
        var offsets: [Int] = []
        for (i, body) in objects.enumerated() {
            offsets.append(pdf.utf8.count)
            pdf += "\(i + 1) 0 obj\n\(body)\nendobj\n"
        }
        let xref = pdf.utf8.count
        pdf += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for o in offsets { pdf += String(format: "%010d 00000 n \n", o) }
        pdf += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        return Data(pdf.utf8)
    }

    static func text(_ data: Data) -> String { PDFDocument(data: data)?.string ?? "" }

    static func bounds(of needle: String, in data: Data) -> CGRect? {
        guard let doc = PDFDocument(data: data), let page = doc.page(at: 0),
              let sel = doc.findString(needle, withOptions: []).first else { return nil }
        return sel.bounds(for: page)
    }
}

final class PDFEngineTests: XCTestCase {
    func testTextItems() throws {
        let doc = try PDFiumDocument(data: SamplePDF.make())
        XCTAssertEqual(doc.pageCount, 1)
        let items = try doc.textItems(page: 0)
        XCTAssertEqual(items.map(\.text), ["Merhaba Dunya", "Hesap: GIZLI-12345 sonu"])
        XCTAssertEqual(items[0].fontSize, 24)
        XCTAssertEqual(items[1].fontSize, 14)
        XCTAssertTrue(items[0].fontName.contains("Helvetica"))
        XCTAssertGreaterThan(items[0].bounds.width, 100)
        XCTAssertEqual(items[0].bounds.minX, 72, accuracy: 3)
    }

    func testReplaceTextKeepsOriginalFontWhenPossible() throws {
        let doc = try PDFiumDocument(data: SamplePDF.make())
        let item = try doc.textItems(page: 0)[0]
        let result = try doc.replaceText(item, with: "Merhaba Güzel Dünya")  // ü WinAnsi'de var
        XCTAssertTrue(result.keptOriginalFont, result.fontUsed)
        XCTAssertGreaterThan(result.widthRatio, 1.2)
        let saved = try doc.save()
        let text = SamplePDF.text(saved)
        XCTAssertTrue(text.contains("Merhaba Güzel Dünya"), text)
        XCTAssertFalse(text.contains("Merhaba Dunya"))
        // Konum korunur.
        let again = try PDFiumDocument(data: saved).textItems(page: 0)
        let edited = try XCTUnwrap(again.first { $0.text.contains("Güzel") })
        XCTAssertEqual(edited.bounds.minX, item.bounds.minX, accuracy: 1)
        XCTAssertEqual(edited.fontSize, 24)
    }

    func testReplaceTextFallsBackForTurkishLetters() throws {
        let doc = try PDFiumDocument(data: SamplePDF.make())
        let item = try doc.textItems(page: 0)[0]
        let result = try doc.replaceText(item, with: "Şişli Ağaç İğne ı")  // Ş ğ İ ı WinAnsi'de yok
        XCTAssertFalse(result.keptOriginalFont)
        XCTAssertEqual(result.fontUsed, "Arial")
        let text = SamplePDF.text(try doc.save())
        XCTAssertTrue(text.contains("Şişli Ağaç İğne ı"), text)
    }

    func testStaleItemIsRejected() throws {
        let doc = try PDFiumDocument(data: SamplePDF.make())
        let item = try doc.textItems(page: 0)[0]
        _ = try doc.replaceText(item, with: "Bir")
        XCTAssertThrowsError(try doc.replaceText(item, with: "İki")) {
            XCTAssertEqual($0 as? PDFEditError, .objectNotFound)
        }
    }

    func testAddAndDeleteText() throws {
        let doc = try PDFiumDocument(data: SamplePDF.make())
        try doc.addText("Yeni satır\nİkinci satır", page: 0, at: CGPoint(x: 100, y: 400), font: .standard, size: 18,
                        color: PDFColor(red: 1, green: 0, blue: 0))
        var items = try doc.textItems(page: 0)
        XCTAssertTrue(items.contains { $0.text == "Yeni satır" && $0.color.red == 1 })
        let second = try XCTUnwrap(items.first { $0.text == "İkinci satır" })
        XCTAssertLessThan(second.bounds.minY, 400 - 15)
        try doc.deleteText(items.first { $0.text.hasPrefix("Hesap") }!)
        items = try doc.textItems(page: 0)
        XCTAssertFalse(items.contains { $0.text.hasPrefix("Hesap") })
        let text = SamplePDF.text(try doc.save())
        XCTAssertTrue(text.contains("İkinci satır"))
        XCTAssertFalse(text.contains("GIZLI"))
    }

    func testRedactionRemovesTextForReal() throws {
        let data = SamplePDF.make()
        let target = try XCTUnwrap(SamplePDF.bounds(of: "GIZLI-12345", in: data))
        let doc = try PDFiumDocument(data: data)
        let report = try doc.redact(page: 0, rects: [target.insetBy(dx: -1, dy: -1)])
        XCTAssertEqual(report.splitTextObjects, 1)
        let saved = try doc.save()
        let text = SamplePDF.text(saved)
        XCTAssertFalse(text.contains("GIZLI"), text)
        XCTAssertFalse(text.contains("12345"), text)
        XCTAssertTrue(text.contains("Hesap:"), text)
        XCTAssertTrue(text.contains("sonu"), text)
        XCTAssertTrue(text.contains("Merhaba Dunya"))
        // Ham dosyada da (eski içerik akışı dahil) kalmamalı.
        let raw = String(decoding: saved, as: UTF8.self)
        XCTAssertFalse(raw.contains("GIZLI"), "Silinen metin dosyanın içinde kaldı")
        // Kalan parçalar yerinde: "sonu" eski konumunda.
        let sonuBefore = try XCTUnwrap(SamplePDF.bounds(of: "sonu", in: data))
        let sonuAfter = try XCTUnwrap(SamplePDF.bounds(of: "sonu", in: saved))
        XCTAssertEqual(sonuAfter.minX, sonuBefore.minX, accuracy: 1.5)
    }

    func testRedactionMasksImagePixelsAndRemovesAnnotations() throws {
        let doc = try PDFiumDocument(data: SamplePDF.make())
        try doc.insertImage(Self.solidImage(width: 100, height: 100), page: 0, in: CGRect(x: 300, y: 300, width: 200, height: 200))
        // Not açıklaması ekle (PDFKit ile).
        let pdf = try XCTUnwrap(PDFDocument(data: try doc.save()))
        let note = PDFAnnotation(bounds: CGRect(x: 310, y: 310, width: 20, height: 20), forType: .text, withProperties: nil)
        note.contents = "gizli not"
        pdf.page(at: 0)!.addAnnotation(note)
        let withNote = try XCTUnwrap(pdf.dataRepresentation())

        let doc2 = try PDFiumDocument(data: withNote)
        let report = try doc2.redact(page: 0, rects: [CGRect(x: 300, y: 300, width: 50, height: 50)])
        XCTAssertEqual(report.maskedImages, 1)
        XCTAssertEqual(report.removedAnnotations, 1)
        let out = try XCTUnwrap(PDFDocument(data: try doc2.save()))
        XCTAssertTrue(out.page(at: 0)!.annotations.isEmpty)
        // Karartılmış köşe siyah, görselin geri kalanı turuncu.
        let render = Self.render(out.page(at: 0)!)
        XCTAssertEqual(Self.pixel(render, x: 320, y: 320), [0, 0, 0])
        let orange = Self.pixel(render, x: 450, y: 450)
        XCTAssertGreaterThan(orange[0], 200); XCTAssertLessThan(orange[2], 80)
    }

    func testInsertedImageKeepsTransparency() throws {
        let doc = try PDFiumDocument(data: SamplePDF.make())
        try doc.insertImage(Self.solidImage(width: 40, height: 20, alpha: 0.5), page: 0, in: CGRect(x: 100, y: 100, width: 80, height: 40))
        let out = try XCTUnwrap(PDFDocument(data: try doc.save()))
        let render = Self.render(out.page(at: 0)!)
        let p = Self.pixel(render, x: 140, y: 120)  // beyaz üzerine %50 turuncu
        XCTAssertGreaterThan(p[2], 100, "\(p)")
        XCTAssertLessThan(p[2], 200, "\(p)")
    }

    func testPasswordHandling() throws {
        let plain = try XCTUnwrap(PDFDocument(data: SamplePDF.make()))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertTrue(plain.write(to: url, withOptions: [.userPasswordOption: "1234", .ownerPasswordOption: "sahip"]))
        let encrypted = try Data(contentsOf: url)

        XCTAssertThrowsError(try PDFiumDocument(data: encrypted)) { XCTAssertEqual($0 as? PDFEditError, .passwordRequired) }
        XCTAssertThrowsError(try PDFiumDocument(data: encrypted, password: "yanlış")) { XCTAssertEqual($0 as? PDFEditError, .wrongPassword) }
        let doc = try PDFiumDocument(data: encrypted, password: "1234")
        XCTAssertTrue(doc.isEncrypted)
        let unlocked = try doc.save(removeSecurity: true)
        let reopened = try XCTUnwrap(PDFDocument(data: unlocked))
        XCTAssertFalse(reopened.isEncrypted)
        XCTAssertTrue(reopened.string?.contains("Merhaba") ?? false)
    }

    // MARK: Yardımcılar

    static func solidImage(width: Int, height: Int, alpha: CGFloat = 1) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 0.5, blue: 0, alpha: alpha))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }

    /// Sayfayı 1 pt = 1 px olarak çizer (y aşağıdan yukarı).
    static func render(_ page: PDFPage) -> CGContext {
        let box = page.bounds(for: .mediaBox)
        let ctx = CGContext(data: nil, width: Int(box.width), height: Int(box.height), bitsPerComponent: 8, bytesPerRow: Int(box.width) * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(.white)
        ctx.fill(CGRect(origin: .zero, size: box.size))
        page.draw(with: .mediaBox, to: ctx)
        return ctx
    }

    static func pixel(_ ctx: CGContext, x: Int, y: Int) -> [Int] {
        let p = ctx.data!.assumingMemoryBound(to: UInt8.self) + (ctx.height - 1 - y) * ctx.bytesPerRow + x * 4
        return [Int(p[0]), Int(p[1]), Int(p[2])]
    }
}

final class PDFEngineTests2: XCTestCase {
    /// Metni yazı olarak değil görüntü olarak içeren "taranmış" PDF.
    static func scannedPDF(_ lines: [String]) -> Data {
        let w = 1700, h = 2200  // ~200 dpi A4'e yakın
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(.white); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = ns
        for (i, line) in lines.enumerated() {
            NSAttributedString(string: line, attributes: [.font: NSFont.systemFont(ofSize: 64), .foregroundColor: NSColor.black])
                .draw(at: CGPoint(x: 150, y: h - 300 - i * 140))
        }
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(cgImage: ctx.makeImage()!, size: NSSize(width: 612, height: 792))
        let doc = PDFDocument()
        doc.insert(PDFPage(image: image)!, at: 0)
        return doc.dataRepresentation()!
    }

    /// Core Graphics ile, gömülü alt küme yazı tipli gerçekçi PDF.
    static func realisticPDF() -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let ctx = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = ns
        NSAttributedString(string: "Müşteri: Ayşe Yılmaz, TC 12345678901, İstanbul",
                           attributes: [.font: NSFont(name: "Helvetica", size: 14)!]).draw(at: CGPoint(x: 72, y: 700))
        NSAttributedString(string: "İkinci satır değişmemeli",
                           attributes: [.font: NSFont(name: "Times New Roman", size: 14)!]).draw(at: CGPoint(x: 72, y: 660))
        NSGraphicsContext.restoreGraphicsState()
        ctx.endPDFPage(); ctx.closePDF()
        return data as Data
    }

    func testOCRAddsSearchableTurkishTextLayer() throws {
        let data = Self.scannedPDF(["Merhaba Dünya", "Şişli Ağaç Çiçek Göl"])
        let doc = try PDFiumDocument(data: data)
        XCTAssertEqual(doc.pagesWithoutText(), [0])
        let report = try doc.addOCRLayer(pages: [0], dpi: 200, token: CancellationFlag()) { _ in }
        XCTAssertGreaterThanOrEqual(report.words, 5)
        XCTAssertTrue(report.text[0]?.contains("Merhaba") ?? false, report.text[0] ?? "")
        XCTAssertEqual(doc.pagesWithoutText(), [])
        let saved = try doc.save()
        let pdf = try XCTUnwrap(PDFDocument(data: saved))
        let text = pdf.string ?? ""
        XCTAssertTrue(text.contains("Dünya"), text)
        XCTAssertTrue(text.contains("Şişli"), text)
        XCTAssertTrue(text.contains("Merhaba Dünya"), "kelimeler arasında boşluk olmalı: \(text)")
        // Bulunan kelime görüntüdeki yerinde olmalı (üst kısım, solda).
        let hit = try XCTUnwrap(pdf.findString("Merhaba", withOptions: []).first)
        let b = hit.bounds(for: pdf.page(at: 0)!)
        XCTAssertEqual(b.minX, 150 * 612 / 1700, accuracy: 12)
        XCTAssertGreaterThan(b.minY, 600)
        // Görüntü değişmez: katman görünmez.
        let before = PDFEngineTests.render(PDFDocument(data: data)!.page(at: 0)!)
        let after = PDFEngineTests.render(pdf.page(at: 0)!)
        XCTAssertEqual(PDFEngineTests.pixel(before, x: 80, y: 700), PDFEngineTests.pixel(after, x: 80, y: 700))
    }

    func testCompressionShrinksLargeImages() throws {
        // Gürültülü büyük görsel → sıkıştırılmamış yer kaplar.
        let w = 2400, h = 3000
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        for y in stride(from: 0, to: h, by: 30) {
            for x in stride(from: 0, to: w, by: 30) {
                ctx.setFillColor(CGColor(red: CGFloat((x * 7) % 255) / 255, green: CGFloat((y * 3) % 255) / 255, blue: CGFloat((x + y) % 255) / 255, alpha: 1))
                ctx.fill(CGRect(x: x, y: y, width: 30, height: 30))
            }
        }
        let doc0 = PDFDocument()
        doc0.insert(PDFPage(image: NSImage(cgImage: ctx.makeImage()!, size: NSSize(width: 612, height: 792)))!, at: 0)
        let data = try XCTUnwrap(doc0.dataRepresentation())
        let doc = try PDFiumDocument(data: data)
        let report = try doc.recompressImages(PDFCompressionSettings(quality: 0.5, maxDPI: 100), token: CancellationFlag()) { _ in }
        XCTAssertEqual(report.recompressed, 1)
        let saved = try doc.save()
        XCTAssertLessThan(saved.count, data.count / 2, "\(data.count) → \(saved.count)")
        XCTAssertNotNil(PDFDocument(data: saved)?.page(at: 0))
    }

    func testRedactionOnEmbeddedSubsetFonts() throws {
        let data = Self.realisticPDF()
        let target = try XCTUnwrap(SamplePDF.bounds(of: "12345678901", in: data))
        let doc = try PDFiumDocument(data: data)
        _ = try doc.redact(page: 0, rects: [target.insetBy(dx: -1, dy: -1)])
        let text = SamplePDF.text(try doc.save())
        XCTAssertFalse(text.contains("12345678901"), text)
        XCTAssertFalse(text.contains("678"), text)
        XCTAssertTrue(text.contains("Ayşe Yılmaz"), text)
        XCTAssertTrue(text.contains("İstanbul"), text)
        XCTAssertTrue(text.contains("İkinci satır değişmemeli"), text)
    }

    func testEditEmbeddedSubsetFontText() throws {
        let doc = try PDFiumDocument(data: Self.realisticPDF())
        let items = try doc.textItems(page: 0)
        // macOS metni özel harflerde böler: "İ" + "kinci satır de" + "ğ" …
        let part = try XCTUnwrap(items.first { $0.text.hasPrefix("kinci") })
        XCTAssertEqual(part.fontName, "TimesNewRomanPSMT")
        // Alt kümedeki harflerle: orijinal yazı tipi korunur.
        let kept = try doc.replaceText(part, with: "kinci satır")
        XCTAssertTrue(kept.keptOriginalFont, kept.fontUsed)
        // Alt kümede olmayan harfler ("Q", "Z") → en yakın yedek (Times New Roman).
        // (Metin çıkarıcı, sonraki nesneyle arasındaki boşluğu da ekleyebilir.)
        let again = try XCTUnwrap(try doc.textItems(page: 0).first { $0.text.trimmingCharacters(in: .whitespaces) == "kinci satır" })
        let r = try doc.replaceText(again, with: "kinci QZ")
        XCTAssertFalse(r.keptOriginalFont)
        XCTAssertEqual(r.fontUsed, "Times New Roman")
        let text = SamplePDF.text(try doc.save())
        XCTAssertTrue(text.contains("kinci QZ"), text)
        XCTAssertTrue(text.contains("Müşteri: Ayşe Yılmaz"), text)
        XCTAssertTrue(text.contains("memeli"), text)
    }

    func testExportPages() throws {
        let doc = try PDFiumDocument(data: SamplePDF.make())
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let urls = try doc.exportPages([0], format: "png", dpi: 144, baseName: "rapor", to: dir, token: CancellationFlag()) { _ in }
        XCTAssertEqual(urls.map(\.lastPathComponent), ["rapor - Sayfa 1.png"])
        XCTAssertEqual(ImageFiles.pixelSize(urls[0])?.width, 1224)
    }
}
