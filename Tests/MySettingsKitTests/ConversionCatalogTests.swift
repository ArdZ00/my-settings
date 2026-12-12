import AppKit
import ConversionKit
import PDFKit
import XCTest
@testable import MySettingsKit

final class ConversionCatalogTests: XCTestCase {
    var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ms-catalog-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    func sampleText() -> NSAttributedString {
        let text = NSMutableAttributedString()
        text.append(NSAttributedString(string: "Başlık Örneği\n", attributes: [.font: NSFont.boldSystemFont(ofSize: 24)]))
        text.append(NSAttributedString(string: "Normal metin, ", attributes: [.font: NSFont.systemFont(ofSize: 12)]))
        text.append(NSAttributedString(string: "kalın", attributes: [.font: NSFont.boldSystemFont(ofSize: 12)]))
        text.append(NSAttributedString(string: " ve bağlantı", attributes: [.font: NSFont.systemFont(ofSize: 12),
                                                                           .link: URL(string: "https://example.com")!]))
        text.append(NSAttributedString(string: ". Çğüşöı\n", attributes: [.font: NSFont.systemFont(ofSize: 12)]))
        return text
    }

    func writeDOCX(_ name: String = "Belge") throws -> URL {
        let url = folder.appendingPathComponent("\(name).docx")
        let text = sampleText()
        try text.data(from: NSRange(location: 0, length: text.length),
                      documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML]).write(to: url)
        return url
    }

    // MARK: Katalog

    func testCatalogMatchesExpectedMatrix() {
        XCTAssertEqual(ConversionCatalog.targets["pdf"], ["docx", "pages", "pptx", "xlsx", "jpg", "png", "epub", "txt", "md"])
        XCTAssertEqual(ConversionCatalog.targets["docx"], ["pages", "pdf", "txt", "md", "html", "epub", "png", "jpg"])
        XCTAssertEqual(ConversionCatalog.targets["gif"], ["mp4", "mov", "mkv", "webm", "avi", "wmv"])
        XCTAssertEqual(ConversionCatalog.targets["mp4"], ["mov", "mkv", "webm", "avi", "wmv", "gif", "mp3", "m4a", "wav", "flac", "ogg"])
        XCTAssertEqual(ConversionCatalog.targets["rar"], ["zip", "tar", "gz"])
        XCTAssertEqual(ConversionCatalog.targets["srt"], ["vtt", "txt"])
        XCTAssertEqual(ConversionCatalog.targets["png"], ["jpg", "webp", "heic", "tiff", "avif", "bmp", "pdf"])
        XCTAssertEqual(FileKind.of(URL(fileURLWithPath: "/a/b.JPEG")), .image)
        XCTAssertEqual(FileKind.of(URL(fileURLWithPath: "/a/b.tgz")), .archive)
        // Ortak hedefler: kesişim, ilk dosyanın sırasıyla.
        let mixed = [URL(fileURLWithPath: "/a/x.mp4"), URL(fileURLWithPath: "/a/y.gif")]
        XCTAssertEqual(ConversionCatalog.targets(for: mixed), ["mov", "mkv", "webm", "avi", "wmv"])
    }

    // MARK: Belgeler

    func testPagesRoundTripKeepsTextAndFormatting() throws {
        let docx = try writeDOCX()
        let pages = try XCTUnwrap(ConversionCatalog.convert(docx, to: "pages").first)
        XCTAssertEqual(pages.lastPathComponent, "Belge.pages")
        XCTAssertTrue(try PagesFile.read(pages).string.contains("Çğüşöı"))
        // Bağlantıyı da sınamak için Pages'i doğrudan biçimli metinden yaz (DOCX bağlantı taşımaz).
        let direct = folder.appendingPathComponent("Doğrudan.pages")
        try PagesFile.data(from: sampleText()).write(to: direct)
        let back = try PagesFile.read(direct)
        XCTAssertTrue(back.string.contains("Başlık Örneği"))
        XCTAssertTrue(back.string.contains("Çğüşöı"))
        var sawBold = false, sawLink = false
        back.enumerateAttributes(in: NSRange(location: 0, length: back.length)) { attributes, range, _ in
            let piece = (back.string as NSString).substring(with: range)
            if piece.contains("kalın"), (attributes[.font] as? NSFont)?.fontDescriptor.symbolicTraits.contains(.bold) == true { sawBold = true }
            if piece.contains("bağlantı"), attributes[.link] != nil { sawLink = true }
        }
        XCTAssertTrue(sawBold, "kalın biçim korunmalı")
        XCTAssertTrue(sawLink, "bağlantı korunmalı")
    }

    func testPagesWithTableAndImage() throws {
        let text = NSMutableAttributedString(attributedString: sampleText())
        let table = NSTextTable(); table.numberOfColumns = 2
        for (r, row) in [["Ad", "Değer"], ["a", "1"]].enumerated() {
            for (c, value) in row.enumerated() {
                let style = NSMutableParagraphStyle()
                style.textBlocks = [NSTextTableBlock(table: table, startingRow: r, rowSpan: 1, startingColumn: c, columnSpan: 1)]
                text.append(NSAttributedString(string: value + "\n", attributes: [.paragraphStyle: style]))
            }
        }
        let image = NSImage(size: NSSize(width: 20, height: 10), flipped: false) { rect in
            NSColor.red.setFill(); rect.fill(); return true
        }
        let png = NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!
        let wrapper = FileWrapper(regularFileWithContents: png); wrapper.preferredFilename = "kirmizi.png"
        text.append(NSAttributedString(attachment: NSTextAttachment(fileWrapper: wrapper)))
        text.append(NSAttributedString(string: "\nSon satır\n"))

        let url = folder.appendingPathComponent("Tablolu.pages")
        try PagesFile.data(from: text).write(to: url)
        let back = try PagesFile.read(url)
        let blocks = RichText.blocks(of: back)
        let tables = blocks.compactMap { block -> [[String]]? in
            if case .table(let rows) = block { return rows.map { $0.map(\.string) } }
            return nil
        }
        XCTAssertEqual(tables.first, [["Ad", "Değer"], ["a", "1"]])
        var images = 0
        back.enumerateAttribute(.attachment, in: NSRange(location: 0, length: back.length)) { value, _, _ in if value != nil { images += 1 } }
        XCTAssertEqual(images, 1)
        XCTAssertTrue(back.string.contains("Son satır"))
    }

    func testDocumentTargetsFromDOCX() throws {
        let docx = try writeDOCX()
        for target in ["txt", "md", "html", "epub", "pdf"] {
            let output = try XCTUnwrap(ConversionCatalog.convert(docx, to: target).first, target)
            XCTAssertEqual(output.pathExtension, target)
            XCTAssertGreaterThan(try Data(contentsOf: output).count, 20, target)
        }
        let md = try String(contentsOf: folder.appendingPathComponent("Belge.md"), encoding: .utf8)
        XCTAssertTrue(md.contains("# Başlık Örneği"), md)
        XCTAssertTrue(md.contains("**kalın**"), md)
        // AppKit'in DOCX yazıcısı bağlantıları kaydetmez; Markdown çevirisini doğrudan sınayalım.
        XCTAssertTrue(RichText.markdown(sampleText()).contains(" [ve bağlantı](https://example.com)"))
        let pdf = try XCTUnwrap(PDFDocument(url: folder.appendingPathComponent("Belge.pdf")))
        XCTAssertTrue(pdf.string?.contains("Çğüşöı") == true)
        if !OfficeRunner.isAvailable {
            // Kendi yolumuz A4 basar; LibreOffice belgenin kendi kâğıt boyutunu kullanır.
            XCTAssertEqual(pdf.page(at: 0)?.bounds(for: .mediaBox).width ?? 0, 595, accuracy: 2)
        }

        // EPUB geri okunabilmeli ve mimetype ilk girdi olmalı.
        let epub = folder.appendingPathComponent("Belge.epub")
        let listing = try ToolProcess.run(URL(fileURLWithPath: "/usr/bin/unzip"), ["-Z1", epub.path]).text
        XCTAssertEqual(listing.split(separator: "\n").first, "mimetype")
        XCTAssertTrue(try EPUBFile.read(epub).string.contains("Başlık Örneği"))
    }

    func testDocumentToImagesMakesPagesFolder() throws {
        let txt = folder.appendingPathComponent("Not.txt")
        try "Merhaba dünya".write(to: txt, atomically: true, encoding: .utf8)
        let outputs = try ConversionCatalog.convert(txt, to: "png")
        XCTAssertEqual(outputs.first?.deletingLastPathComponent().lastPathComponent, "Not - Pages")
        XCTAssertEqual(outputs.first?.lastPathComponent, "Page 001.png")
    }

    func testMarkdownToDOCXKeepsHeadings() throws {
        let md = folder.appendingPathComponent("Notlar.md")
        try "# Ana başlık\n\nBir **kalın** söz.\n\n- madde bir\n- madde iki\n".write(to: md, atomically: true, encoding: .utf8)
        let docx = try XCTUnwrap(ConversionCatalog.convert(md, to: "docx").first)
        let back = try DocumentConversion.read(docx)
        XCTAssertTrue(back.string.contains("Ana başlık"))
        XCTAssertTrue(back.string.contains("madde iki"))
    }

    func testHTMLToPDFDoesNotLoadRemoteContent() throws {
        let html = folder.appendingPathComponent("Sayfa.html")
        try #"<html><body><h1>Yerel</h1><img src="https://example.invalid/x.png"></body></html>"#
            .write(to: html, atomically: true, encoding: .utf8)
        let pdf = try XCTUnwrap(ConversionCatalog.convert(html, to: "pdf").first)
        XCTAssertTrue(PDFDocument(url: pdf)?.string?.contains("Yerel") == true)
    }

    func testTextClippingAndRTFD() throws {
        let clip = folder.appendingPathComponent("Kırpıntı.textclipping")
        let plist: [String: Any] = ["UTI-Data": ["public.utf8-plain-text": "Kırpıntı metni"]]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0).write(to: clip)
        let txt = try XCTUnwrap(ConversionCatalog.convert(clip, to: "txt").first)
        XCTAssertEqual(try String(contentsOf: txt, encoding: .utf8), "Kırpıntı metni\n")

        let rtfd = folder.appendingPathComponent("Zengin.rtfd")
        let text = sampleText()
        try text.fileWrapper(from: NSRange(location: 0, length: text.length),
                             documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd])
            .write(to: rtfd, options: .atomic, originalContentsURL: nil)
        XCTAssertEqual(ConversionCatalog.targets(for: [rtfd]).first, "docx")
        let docx = try XCTUnwrap(ConversionCatalog.convert(rtfd, to: "docx").first)
        XCTAssertTrue(try DocumentConversion.read(docx).string.contains("Çğüşöı"))
    }

    func testOriginalIsUntouchedAndNamesDoNotCollide() throws {
        let docx = try writeDOCX()
        let before = try Data(contentsOf: docx)
        let first = try XCTUnwrap(ConversionCatalog.convert(docx, to: "txt").first)
        let second = try XCTUnwrap(ConversionCatalog.convert(docx, to: "txt").first)
        XCTAssertEqual(first.lastPathComponent, "Belge.txt")
        XCTAssertEqual(second.lastPathComponent, "Belge 2.txt")
        XCTAssertEqual(try Data(contentsOf: docx), before)
    }

    // MARK: Altyazı, tablo, arşiv

    func testSubtitles() throws {
        let srt = folder.appendingPathComponent("Film.srt")
        try "1\n00:00:01,500 --> 00:00:03,000\nMerhaba\n\n2\n00:01:02,000 --> 00:01:04,250\n<i>İkinci</i> satır\nalt\n"
            .write(to: srt, atomically: true, encoding: .utf8)
        let vtt = try XCTUnwrap(ConversionCatalog.convert(srt, to: "vtt").first)
        let vttText = try String(contentsOf: vtt, encoding: .utf8)
        XCTAssertTrue(vttText.hasPrefix("WEBVTT\n\n00:00:01.500 --> 00:00:03.000\nMerhaba"), vttText)
        let back = try XCTUnwrap(ConversionCatalog.convert(vtt, to: "srt").first)
        XCTAssertEqual(SubtitleText.parse(try String(contentsOf: back, encoding: .utf8)), SubtitleText.parse(try String(contentsOf: srt, encoding: .utf8)))
        let txt = try XCTUnwrap(ConversionCatalog.convert(srt, to: "txt").first)
        XCTAssertEqual(try String(contentsOf: txt, encoding: .utf8), "Merhaba\n<i>İkinci</i> satır\nalt\n")
    }

    func testCSVTSV() throws {
        let csv = folder.appendingPathComponent("Tablo.csv")
        try "ad,not\n\"Yılmaz, Ali\",\"çok \"\"iyi\"\"\"\nAyşe,90\n".write(to: csv, atomically: true, encoding: .utf8)
        let tsv = try XCTUnwrap(ConversionCatalog.convert(csv, to: "tsv").first)
        XCTAssertEqual(try String(contentsOf: tsv, encoding: .utf8), "ad\tnot\nYılmaz, Ali\t\"çok \"\"iyi\"\"\"\nAyşe\t90\n")
        if !OfficeRunner.isAvailable {
            let pdf = try XCTUnwrap(ConversionCatalog.convert(csv, to: "pdf").first)
            let pdfText = PDFDocument(url: pdf)?.string ?? "<boş>"
            XCTAssertTrue(pdfText.contains("Yılmaz, Ali"), pdfText)
            XCTAssertThrowsError(try ConversionCatalog.convert(csv, to: "xlsx")) { error in
                XCTAssertEqual(error as? ConversionError, .toolMissing("LibreOffice"))
            }
        }
    }

    func testArchivesExtractAndConvert() throws {
        let source = folder.appendingPathComponent("Proje", isDirectory: true)
        try FileManager.default.createDirectory(at: source.appendingPathComponent("alt"), withIntermediateDirectories: true)
        try "bir".write(to: source.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "iki".write(to: source.appendingPathComponent("alt/b.txt"), atomically: true, encoding: .utf8)
        let zip = folder.appendingPathComponent("Proje.zip")
        try ToolProcess.run(URL(fileURLWithPath: "/usr/bin/ditto"), ["-c", "-k", "--keepParent", source.path, zip.path])

        let gz = try XCTUnwrap(ConversionCatalog.convert(zip, to: "gz").first)
        XCTAssertEqual(gz.lastPathComponent, "Proje.tar.gz")
        let tar = try XCTUnwrap(ConversionCatalog.convert(gz, to: "tar").first)
        XCTAssertEqual(tar.lastPathComponent, "Proje.tar")
        let extracted = try ArchiveTools.extract(tar)
        XCTAssertEqual(extracted.lastPathComponent, "Proje Extracted")
        XCTAssertEqual(try String(contentsOf: extracted.appendingPathComponent("Proje/alt/b.txt"), encoding: .utf8), "iki")
    }

    func testArchiveWithPathTraversalIsContained() throws {
        // "../kaçak.txt" girdisi olan bir tar: bsdtar bunu reddeder ya da klasör içinde tutar.
        let work = folder.appendingPathComponent("w", isDirectory: true)
        try FileManager.default.createDirectory(at: work.appendingPathComponent("in"), withIntermediateDirectories: true)
        try "x".write(to: work.appendingPathComponent("kacak.txt"), atomically: true, encoding: .utf8)
        let tar = folder.appendingPathComponent("Kötü.tar")
        try ToolProcess.run(URL(fileURLWithPath: "/usr/bin/bsdtar"), ["-c", "-f", tar.path, "-P", "-C", work.appendingPathComponent("in").path, "../kacak.txt"])
        _ = try? ArchiveTools.extract(tar)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("kacak.txt").path))
    }

    // MARK: PDF

    func makePDF(_ name: String, pages: Int) throws -> URL {
        let url = folder.appendingPathComponent("\(name).pdf")
        var box = CGRect(x: 0, y: 0, width: 300, height: 400)
        let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
        for index in 0..<pages {
            context.beginPDFPage(nil)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: "\(name) sayfa \(index + 1)",
                                                                           attributes: [.font: NSFont.systemFont(ofSize: 20)]))
            context.textPosition = CGPoint(x: 20, y: 200)
            CTLineDraw(line, context)
            context.endPDFPage()
        }
        context.closePDF()
        return url
    }

    func testMergeSplitRender() throws {
        let a = try makePDF("A", pages: 2), b = try makePDF("B", pages: 1)
        let merged = try PDFPageTools.merge([a, b])
        XCTAssertEqual(merged.lastPathComponent, "A - Merged.pdf")
        let document = try XCTUnwrap(PDFDocument(url: merged))
        XCTAssertEqual(document.pageCount, 3)
        XCTAssertTrue(document.page(at: 2)?.string?.contains("B sayfa 1") == true)

        let parts = try PDFPageTools.split(merged)
        XCTAssertEqual(parts.map(\.lastPathComponent), ["Pages 001-001.pdf", "Pages 002-002.pdf", "Pages 003-003.pdf"])
        XCTAssertEqual(parts.first?.deletingLastPathComponent().lastPathComponent, "A - Merged - Pages")
        XCTAssertTrue(PDFDocument(url: parts[1])?.string?.contains("A sayfa 2") == true)

        let images = try ConversionCatalog.convert(a, to: "jpg")
        XCTAssertEqual(images.map(\.lastPathComponent), ["Page 001.jpg", "Page 002.jpg"])
        let image = try XCTUnwrap(NSImage(contentsOf: images[0])?.representations.first)
        XCTAssertEqual(image.pixelsWide, 300 * 200 / 72, accuracy: 2)

        let text = try XCTUnwrap(ConversionCatalog.convert(a, to: "txt").first)
        XCTAssertTrue(try String(contentsOf: text, encoding: .utf8).contains("A sayfa 2"))
        let pages = try XCTUnwrap(ConversionCatalog.convert(a, to: "pages").first)
        XCTAssertTrue(try PagesFile.read(pages).string.contains("A sayfa 1"))
    }

    // MARK: Ses ve video (ffmpeg kuruluysa)

    func testMediaConversionAndMute() throws {
        try XCTSkipIf(ToolLocator.find("ffmpeg") == nil, "ffmpeg kurulu değil")
        let ffmpeg = try XCTUnwrap(ToolLocator.find("ffmpeg"))
        let video = folder.appendingPathComponent("Klip.mov")
        try ToolProcess.run(ffmpeg, ["-v", "error", "-f", "lavfi", "-i", "testsrc=size=161x91:rate=10:duration=1",
                                     "-f", "lavfi", "-i", "sine=frequency=440:duration=1", "-shortest",
                                     "-c:v", "png", "-c:a", "aac", video.path])
        var reported: [Double] = []
        let mp4 = try XCTUnwrap(ConversionCatalog.convert(video, to: "mp4", progress: { if let v = $0 { reported.append(v) } }).first)
        XCTAssertEqual(mp4.lastPathComponent, "Klip.mp4")
        XCTAssertEqual(reported.last, 1)
        let probe = try MediaConverter.probe(mp4)
        XCTAssertTrue(probe.hasVideo && probe.hasAudio)
        XCTAssertEqual(probe.duration ?? 0, 1, accuracy: 0.2)

        for target in ["gif", "webm", "mp3", "flac"] {
            let output = try XCTUnwrap(ConversionCatalog.convert(video, to: target).first, target)
            XCTAssertGreaterThan(try Data(contentsOf: output).count, 100, target)
        }
        let muted = try MediaConverter.mute(video)
        XCTAssertEqual(muted.lastPathComponent, "Klip Muted.mov")
        XCTAssertFalse(try MediaConverter.probe(muted).hasAudio)

        let mp3 = folder.appendingPathComponent("Klip.mp3")
        for target in ["m4a", "wav", "ogg", "opus", "aiff", "wma"] {
            XCTAssertNoThrow(try ConversionCatalog.convert(mp3, to: target), target)
        }
        XCTAssertThrowsError(try MediaConverter.mute(mp3))
    }

    func testCancelStopsMedia() throws {
        try XCTSkipIf(ToolLocator.find("ffmpeg") == nil, "ffmpeg kurulu değil")
        let ffmpeg = try XCTUnwrap(ToolLocator.find("ffmpeg"))
        let video = folder.appendingPathComponent("Uzun.mp4")
        try ToolProcess.run(ffmpeg, ["-v", "error", "-f", "lavfi", "-i", "testsrc=size=1280x720:rate=30:duration=20",
                                     "-c:v", "libx264", "-preset", "ultrafast", video.path])
        let flag = CancellationFlag()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { flag.raise() }
        XCTAssertThrowsError(try ConversionCatalog.convert(video, to: "webm", cancel: flag)) { error in
            XCTAssertEqual(error as? ConversionError, .cancelled)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Uzun.webm").path))
    }
}
