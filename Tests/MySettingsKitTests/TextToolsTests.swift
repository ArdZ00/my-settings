import Vision
import ConversionKit
import XCTest
import CoreGraphics
@testable import MySettingsKit

final class TextCleanerTests: XCTestCase {
    func testJoinWrappedLinesDehyphenates() {
        let input = "Bu bir uzun cüm-\nledir ve satır\nsonunda kırıl-\nmıştır.\n\nİkinci paragraf\nburada."
        XCTAssertEqual(TextOperation.joinWrappedLines.apply(input),
                       "Bu bir uzun cümledir ve satır sonunda kırılmıştır.\n\nİkinci paragraf burada.")
        // Büyük harfle başlayan devam satırında tire korunur (ör. "Türk-\nAlman").
        XCTAssertEqual(TextCleaner.joinWrappedLines("Türk-\nAlman"), "Türk- Alman")
    }

    func testSpacesAndBlankLines() {
        XCTAssertEqual(TextCleaner.collapseSpaces("  a   b\t\tc  \n d  "), "a b c\nd")
        XCTAssertEqual(TextCleaner.collapseBlankLines("a\n\n\n  \nb\n\nc"), "a\n\nb\n\nc")
        XCTAssertEqual(TextOperation.removeBlankLines.apply("a\n\n \nb"), "a\nb")
        XCTAssertEqual(TextCleaner.removeLineBreaks("a\r\nb\n\nc"), "a b c")
    }

    func testTurkishCase() {
        XCTAssertEqual(TextOperation.upper.apply("istanbul ılık"), "İSTANBUL ILIK")
        XCTAssertEqual(TextOperation.lower.apply("İSTANBUL ILIK"), "istanbul ılık")
        XCTAssertEqual(TextOperation.title.apply("İSTANBUL'DA ılık bir gün"), "İstanbul'da Ilık Bir Gün")
        XCTAssertEqual(TextOperation.sentence.apply("BUGÜN HAVA İYİ. IRMAK KENARINA GİDELİM! değil mi?"),
                       "Bugün hava iyi. Irmak kenarına gidelim! Değil mi?")
    }

    func testTurkishSortAndDedupe() {
        XCTAssertEqual(TextCleaner.sortLines("şeker\nçay\nzeytin\ncam\nsu\nıhlamur\nincir\ndosya 10\ndosya 2", descending: false),
                       "cam\nçay\ndosya 2\ndosya 10\nıhlamur\nincir\nsu\nşeker\nzeytin")
        XCTAssertEqual(TextOperation.sortDescending.apply("a\nc\nb"), "c\nb\na")
        XCTAssertEqual(TextCleaner.dedupeLines("elma\nArmut\nelma\n\n\narmut", caseSensitive: true), "elma\nArmut\n\n\narmut")
        XCTAssertEqual(TextCleaner.dedupeLines("elma\nArmut\narmut", caseSensitive: false), "elma\nArmut")
        XCTAssertEqual(TextOperation.reverseLines.apply("1\n2\n3"), "3\n2\n1")
    }

    func testAsciiFoldAndStats() {
        XCTAssertEqual(TextCleaner.asciiFold("Çığ Şöyle Ünlü İğne ıŞık"), "Cig Soyle Unlu Igne iSik")
        let s = TextCleaner.statistics("Merhaba dünya.\nİkinci satır\n\nYeni paragraf")
        XCTAssertEqual(s.words, 6)
        XCTAssertEqual(s.lines, 4)
        XCTAssertEqual(s.paragraphs, 2)
        XCTAssertEqual(s.readingMinutes, 1)
        XCTAssertEqual(TextCleaner.statistics("").words, 0)
    }
}

final class MarkdownHTMLTests: XCTestCase {
    func body(_ md: String) -> String { MarkdownHTML.body(md) }

    func testHeadingsParagraphsAndInline() {
        XCTAssertEqual(body("# Başlık #\n\nMetin **kalın** ve *italik* ve `kod <b>` ve ~~sil~~."),
                       "<h1 id=\"başlık\">Başlık</h1>\n<p>Metin <strong>kalın</strong> ve <em>italik</em> ve <code>kod &lt;b&gt;</code> ve <del>sil</del>.</p>")
        XCTAssertEqual(body("Alt\n==="), "<h1 id=\"alt\">Alt</h1>")
        XCTAssertEqual(body("satır  \nyeni"), "<p>satır<br>\nyeni</p>")
        XCTAssertEqual(body("dosya_adi_burada ve _vurgu_"), "<p>dosya_adi_burada ve <em>vurgu</em></p>")
        XCTAssertEqual(body("**kalın *iç içe* metin**"), "<p><strong>kalın <em>iç içe</em> metin</strong></p>")
        XCTAssertEqual(body("2 * 3 * 4"), "<p>2 * 3 * 4</p>")
        XCTAssertEqual(body("\\*değil\\*"), "<p>*değil*</p>")
    }

    func testEscapesRawHTMLAndUnsafeLinks() {
        XCTAssertEqual(body("<script>alert(1)</script>"), "<p>&lt;script&gt;alert(1)&lt;/script&gt;</p>")
        XCTAssertEqual(body("[x](javascript:alert(1))"), "<p><a href=\"#\">x</a></p>")
    }

    func testLinksAndImages() {
        XCTAssertEqual(body("[Site](https://example.com \"Başlık\") ve https://a.com/b_(c)."),
                       "<p><a href=\"https://example.com\" title=\"Başlık\">Site</a> ve <a href=\"https://a.com/b_(c)\">https://a.com/b_(c)</a>.</p>")
        XCTAssertEqual(body("![Logo **x**](img/logo.png)"), "<p><img src=\"img/logo.png\" alt=\"Logo x\"></p>")
        XCTAssertEqual(MarkdownHTML.body("![a](a.png)") { _ in "data:image/png;base64,AA" },
                       "<p><img src=\"data:image/png;base64,AA\" alt=\"a\"></p>")
        XCTAssertEqual(MarkdownHTML.imageSources("![a](a.png) ![b](b.jpg) ![a](a.png)"), ["a.png", "b.jpg"])
    }

    func testLists() {
        XCTAssertEqual(body("- bir\n- iki\n  - alt\n- üç"),
                       "<ul>\n<li>bir</li>\n<li>iki\n<ul>\n<li>alt</li>\n</ul></li>\n<li>üç</li>\n</ul>")
        XCTAssertEqual(body("3. üç\n4. dört"), "<ol start=\"3\">\n<li>üç</li>\n<li>dört</li>\n</ol>")
        XCTAssertEqual(body("- a\n\n- b"), "<ul>\n<li><p>a</p></li>\n<li><p>b</p></li>\n</ul>")
        XCTAssertEqual(body("- [ ] yap\n- [x] bitti"),
                       "<ul>\n<li class=\"task\"><input type=\"checkbox\" disabled> yap</li>\n<li class=\"task\"><input type=\"checkbox\" checked disabled> bitti</li>\n</ul>")
        XCTAssertEqual(body("Paragraf\n- madde"), "<p>Paragraf</p>\n<ul>\n<li>madde</li>\n</ul>")
    }

    func testCodeQuoteRuleTable() {
        XCTAssertEqual(body("```swift\nlet a = 1 < 2\n```"), "<pre><code class=\"language-swift\">let a = 1 &lt; 2\n</code></pre>")
        XCTAssertEqual(body("> alıntı\ndevam\n\n---"), "<blockquote>\n<p>alıntı\ndevam</p>\n</blockquote>\n<hr>")
        XCTAssertEqual(body("| Ad | Yaş |\n|:---|---:|\n| Ali | 30 |\n| Ayşe |"),
                       "<table>\n<thead><tr><th style=\"text-align:left\">Ad</th><th style=\"text-align:right\">Yaş</th></tr></thead>\n<tbody>\n<tr><td style=\"text-align:left\">Ali</td><td style=\"text-align:right\">30</td></tr>\n<tr><td style=\"text-align:left\">Ayşe</td><td style=\"text-align:right\"></td></tr>\n</tbody>\n</table>")
    }

    func testDocumentAndLocalImageSandbox() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("img"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let png = folder.appendingPathComponent("img/a.png")
        try ImageFileWriter.write(try QRGenerator.image(for: "x", moduleSize: 2), to: png)
        XCTAssertEqual(MarkdownExport.localImage("img/a.png", in: folder)?.lastPathComponent, "a.png")
        XCTAssertNil(MarkdownExport.localImage("../etc/passwd", in: folder))
        XCTAssertNil(MarkdownExport.localImage("/etc/hosts", in: folder))
        XCTAssertNil(MarkdownExport.localImage("https://example.com/a.png", in: folder))
        let html = MarkdownExport.html("# T\n![a](img/a.png)", title: "T <x>", baseFolder: folder)
        XCTAssertTrue(html.contains("<title>T &lt;x&gt;</title>"))
        XCTAssertTrue(html.contains("src=\"data:image/png;base64,"))
    }

    func testMarkdownToPDF() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try ImageFileWriter.write(try QRGenerator.image(for: "pdf", moduleSize: 4), to: folder.appendingPathComponent("q.png"))
        let out = folder.appendingPathComponent("çıktı.pdf")
        let md = "# Markdown Başlığı\n\nTürkçe metin: ığüşöç İĞÜŞÖÇ.\n\n![qr](q.png)\n\n" + (1...120).map { "- madde \($0)" }.joined(separator: "\n")
        try MarkdownExport.pdf(md, title: "Deneme", baseFolder: folder, to: out, token: CancellationFlag())
        let doc = try PDFiumDocument(data: try Data(contentsOf: out))
        XCTAssertGreaterThan(doc.pageCount, 1, "120 madde birden fazla sayfaya taşmalı")
        let text = doc.text(page: 0)
        XCTAssertTrue(text.contains("Markdown Başlığı"), text)
        XCTAssertTrue(text.contains("ığüşöç İĞÜŞÖÇ"), text)
        // Gömülü QR görseli çizilmiş mi? Sayfada okunabilir bir QR olmalı.
        let page = try doc.render(page: 0, scale: 3)
        let png = folder.appendingPathComponent("page.png")
        try ImageFileWriter.write(page, to: png)
        XCTAssertEqual(try QRReader.texts(in: png), ["pdf"])
    }
}

final class QRAndTextImageTests: XCTestCase {
    func temp(_ name: String) -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "-" + name) }

    func testQRRoundTrip() throws {
        for (text, level) in [("https://örnek.com.tr/ğüşiöç?a=1", QRCorrection.medium),
                              (QRPayload.wifi(ssid: "Ev;Ağı", password: "p:a\\ss"), .high),
                              (String(repeating: "Uzun metin ", count: 60), .low)] {
            let url = temp("qr.png")
            defer { try? FileManager.default.removeItem(at: url) }
            let image = try QRGenerator.image(for: text, correction: level, moduleSize: 6,
                                              foreground: RGBAColor(0.1, 0.2, 0.5), background: .white)
            XCTAssertEqual(image.width, image.height)
            XCTAssertEqual(image.width % 6, 0)
            try ImageFileWriter.write(image, to: url)
            XCTAssertEqual(try QRReader.texts(in: url), [text])
        }
        XCTAssertEqual(QRPayload.wifi(ssid: "Ev;Ağı", password: "p:a\\ss"), "WIFI:T:WPA;S:Ev\\;Ağı;P:p\\:a\\\\ss;;")
        XCTAssertEqual(QRPayload.wifi(ssid: "Açık", password: ""), "WIFI:T:nopass;S:Açık;;")
    }

    func testQRErrors() {
        XCTAssertThrowsError(try QRGenerator.image(for: ""))
        XCTAssertThrowsError(try QRGenerator.image(for: "a", foreground: RGBAColor(0.9, 0.9, 0.9), background: .white))
        XCTAssertThrowsError(try QRGenerator.image(for: String(repeating: "x", count: 5000), correction: .high))
        // Saydam arka planda koyu kod geçerli
        XCTAssertNoThrow(try QRGenerator.image(for: "a", background: .clear))
    }

    func testTextImageRendersAndIsReadable() throws {
        var style = TextImageStyle()
        style.fontName = "Helvetica Neue"
        style.fontSize = 40
        style.color = RGBAColor(0.8, 0, 0)
        style.background = .white
        let text = "Merhaba Dünya\nIğdır Şişli Çağlayan"
        let image = try TextImageRenderer.render(text, style: style)
        let size = TextImageRenderer.size(of: text, style: style)
        XCTAssertEqual(image.width, Int((size.width * 2).rounded(.up)))
        XCTAssertGreaterThan(image.height, Int(40 * 2 * 2), "iki satır")
        let lines = try TextRecognizer.recognize(image)
        XCTAssertEqual(lines.map(\.text), ["Merhaba Dünya", "Iğdır Şişli Çağlayan"])

        // Satır sınırı: uzun metin kaydırılır, genişlik sınırı aşılmaz.
        style.maxWidth = 300
        let wrapped = try TextImageRenderer.render(String(repeating: "kelime ", count: 30), style: style)
        XCTAssertEqual(wrapped.width, Int(((300 + style.padding * 2) * 2).rounded(.up)))
        XCTAssertGreaterThan(wrapped.height, image.height)

        // Saydam arka plan: köşe pikseli saydam.
        style.background = nil
        let clear = try TextImageRenderer.render("a", style: style)
        XCTAssertEqual(alpha(clear, 0, 0), 0)
        XCTAssertFalse(TextImageRenderer.fontFamilies().isEmpty)
    }

    func alpha(_ image: CGImage, _ x: Int, _ y: Int) -> UInt8 {
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        return px[3]
    }
}

final class TextExtractorTests: XCTestCase {
    func testExtractFromImageAndPDF() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        var style = TextImageStyle()
        style.fontSize = 36
        let img = folder.appendingPathComponent("not.png")
        try ImageFileWriter.write(try TextImageRenderer.render("Toplantı saat 14:30\n\n\n\nGündem: bütçe", style: style), to: img)
        let before = try Data(contentsOf: img)

        // Metin katmanlı PDF (SamplePDF) + taranmış PDF
        let textPDF = folder.appendingPathComponent("metin.pdf")
        try SamplePDF.make(lines: [("Hello PDF layer", 18, 72, 700)]).write(to: textPDF)

        let result = try TextExtractor.extract([img, textPDF], token: CancellationFlag()) { _, _ in }
        XCTAssertTrue(result.failures.isEmpty, "\(result.failures)")
        XCTAssertEqual(result.sections.count, 2)
        // Vision bazen "ı"yı "i" okur; paragraf yapısı ve geri kalan Türkçe harfler kesin olmalı.
        XCTAssertEqual(TextCleaner.asciiFold(result.sections[0].text), "Toplanti saat 14:30\n\nGundem: butce")
        XCTAssertTrue(result.sections[0].text.hasSuffix("Gündem: bütçe"))
        XCTAssertFalse(result.sections[0].fromTextLayer)
        XCTAssertTrue(result.sections[1].fromTextLayer)
        XCTAssertEqual(result.sections[1].page, 1)
        XCTAssertTrue(result.sections[1].text.contains("Hello PDF layer"))
        XCTAssertTrue(result.markdown.contains("# not.png"))
        XCTAssertTrue(result.markdown.contains("## Sayfa 1"))
        XCTAssertEqual(try Data(contentsOf: img), before, "kaynak dosya değişmemeli")

        // Bozuk dosya tüm işi durdurmaz; hata listelenir.
        let bad = folder.appendingPathComponent("bozuk.png")
        try Data("değil".utf8).write(to: bad)
        let partial = try TextExtractor.extract([bad, img], token: CancellationFlag()) { _, _ in }
        XCTAssertEqual(partial.failures.count, 1)
        XCTAssertEqual(partial.sections.count, 1)

        // İptal
        let token = CancellationFlag(); token.raise()
        XCTAssertThrowsError(try TextExtractor.extract([img], token: token) { _, _ in })
    }

    func testOrientationIsApplied() throws {
        // EXIF yönü 6 (90° saat yönü) olan JPEG: Vision'a düz görüntü gitmeli.
        var style = TextImageStyle(); style.fontSize = 40
        let upright = try TextImageRenderer.render("Yan duran yazi", style: style)
        let w = upright.width, h = upright.height
        let ctx = CGContext(data: nil, width: h, height: w, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        // Görüntüyü saat yönünün tersine 90° döndürerek kaydet; EXIF 6 onu geri düzeltir.
        ctx.translateBy(x: CGFloat(h), y: 0)
        ctx.rotate(by: .pi / 2)
        ctx.draw(upright, in: CGRect(x: 0, y: 0, width: w, height: h))
        let rotated = ctx.makeImage()!
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, rotated, [kCGImagePropertyOrientation: 6] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        let fixed = try TextExtractor.orientedImage(url)
        XCTAssertEqual(fixed.width, w)
        XCTAssertEqual(try TextRecognizer.recognize(fixed).map(\.text), ["Yan duran yazi"])
    }
}

/// Testlerde QR kodlarını okumak için (Apple Vision).
enum QRReader {
    static func texts(in url: URL) throws -> [String] {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try VNImageRequestHandler(url: url).perform([request])
        return (request.results ?? []).compactMap(\.payloadStringValue)
    }
}
