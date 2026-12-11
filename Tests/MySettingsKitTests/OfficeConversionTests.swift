import AppKit
import ConversionKit
import PDFKit
import XCTest
@testable import MySettingsKit

/// LibreOffice gerektiren dönüşümler. LibreOffice yoksa atlanır; denemek için
/// MYSETTINGS_SOFFICE=/yol/LibreOffice.app/Contents/MacOS/soffice ile çalıştırın.
final class OfficeConversionTests: XCTestCase {
    var folder: URL!

    override func setUpWithError() throws {
        try XCTSkipUnless(OfficeRunner.isAvailable, "LibreOffice bulunamadı")
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ms-office-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { if let folder { try? FileManager.default.removeItem(at: folder) } }

    func testSpreadsheets() throws {
        let csv = folder.appendingPathComponent("Notlar.csv")
        try "ad,puan\nAyşe,90\n\"Yılmaz, Ali\",85\n".write(to: csv, atomically: true, encoding: .utf8)
        let xlsx = try XCTUnwrap(ConversionCatalog.convert(csv, to: "xlsx").first)
        XCTAssertEqual(xlsx.lastPathComponent, "Notlar.xlsx")
        for target in ["ods", "tsv", "pdf"] {
            let output = try XCTUnwrap(ConversionCatalog.convert(xlsx, to: target).first, target)
            XCTAssertEqual(output.pathExtension, target)
        }
        let back = try XCTUnwrap(ConversionCatalog.convert(xlsx, to: "csv").first)
        XCTAssertEqual(back.lastPathComponent, "Notlar 2.csv")
        XCTAssertEqual(try String(contentsOf: back, encoding: .utf8).trimmingCharacters(in: .newlines),
                       "ad,puan\nAyşe,90\n\"Yılmaz, Ali\",85")
        let tsv = try String(contentsOf: folder.appendingPathComponent("Notlar.tsv"), encoding: .utf8)
        XCTAssertTrue(tsv.contains("Yılmaz, Ali\t85"), tsv)
        XCTAssertTrue(PDFDocument(url: folder.appendingPathComponent("Notlar.pdf"))?.string?.contains("Ayşe") == true)
    }

    func testWordToPDFUsesOffice() throws {
        let text = NSAttributedString(string: "Office yolu Çğüşöı\n", attributes: [.font: NSFont.systemFont(ofSize: 14)])
        let docx = folder.appendingPathComponent("Rapor.docx")
        try text.data(from: NSRange(location: 0, length: text.length),
                      documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML]).write(to: docx)
        let pdf = try XCTUnwrap(ConversionCatalog.convert(docx, to: "pdf").first)
        XCTAssertEqual(pdf.lastPathComponent, "Rapor.pdf")
        let producer = PDFDocument(url: pdf)?.documentAttributes?[PDFDocumentAttribute.producerAttribute] as? String ?? ""
        XCTAssertTrue(producer.contains("LibreOffice"), producer)
        XCTAssertTrue(PDFDocument(url: pdf)?.string?.contains("Çğüşöı") == true)
        let pngs = try ConversionCatalog.convert(docx, to: "png")
        XCTAssertEqual(pngs.map(\.lastPathComponent), ["Page 001.png"])
        XCTAssertEqual(pngs.first?.deletingLastPathComponent().lastPathComponent, "Rapor - Pages")
    }

    func testPDFToPresentationAndBack() throws {
        let pdf = folder.appendingPathComponent("Sunum.pdf")
        var box = CGRect(x: 0, y: 0, width: 640, height: 360)
        let context = try XCTUnwrap(CGContext(pdf as CFURL, mediaBox: &box, nil))
        for title in ["Birinci slayt", "İkinci slayt"] {
            context.beginPDFPage(nil)
            context.textPosition = CGPoint(x: 40, y: 180)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 32)])), context)
            context.endPDFPage()
        }
        context.closePDF()
        let pptx = try XCTUnwrap(ConversionCatalog.convert(pdf, to: "pptx").first)
        XCTAssertEqual(pptx.lastPathComponent, "Sunum.pptx")
        let images = try ConversionCatalog.convert(pptx, to: "jpg")
        XCTAssertEqual(images.count, 2)
        let again = try XCTUnwrap(ConversionCatalog.convert(pptx, to: "pdf").first)
        XCTAssertEqual(again.lastPathComponent, "Sunum 2.pdf")
        XCTAssertEqual(PDFDocument(url: again)?.pageCount, 2)

        let xlsx = try XCTUnwrap(ConversionCatalog.convert(pdf, to: "xlsx").first)
        XCTAssertEqual(xlsx.deletingLastPathComponent().standardizedFileURL, folder.standardizedFileURL)
        XCTAssertEqual(xlsx.lastPathComponent, "Sunum.xlsx")
    }

    func testOfficeDoesNotTouchUserProfile() throws {
        let profile = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/LibreOffice")
        let existed = FileManager.default.fileExists(atPath: profile.path)
        let txt = folder.appendingPathComponent("Kısa.txt")
        try "merhaba".write(to: txt, atomically: true, encoding: .utf8)
        _ = try ConversionCatalog.convert(txt, to: "docx")
        XCTAssertEqual(FileManager.default.fileExists(atPath: profile.path), existed)
    }
}
