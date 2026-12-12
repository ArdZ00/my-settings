import XCTest
import PDFKit
@testable import MySettingsKit

final class PDFWorkingCopyTests: XCTestCase {
    let src = URL(fileURLWithPath: "/tmp/kaynak.pdf")

    func threePages() throws -> Data {
        let doc = PDFDocument()
        for (i, text) in ["Bir", "İki", "Üç"].enumerated() {
            let page = PDFDocument(data: SamplePDF.make(lines: [(text == "İki" ? "Iki" : text == "Üç" ? "Uc" : text, 30, 72, 700)]))!.page(at: 0)!
            doc.insert(page, at: i)
        }
        return doc.dataRepresentation()!
    }

    func pageTexts(_ w: PDFWorkingCopy) -> [String] {
        (0..<w.pageCount).map { w.document.page(at: $0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
    }

    func testMixedUndoRedo() throws {
        let w = try PDFWorkingCopy(data: SamplePDF.make(), sourceURL: src)
        XCTAssertFalse(w.isDirty); XCTAssertFalse(w.canUndo)
        // 1) Gerçek metin düzenleme (PDFium)
        try w.edit("Metni düzenle") { doc in
            _ = try doc.replaceText(try doc.textItems(page: 0)[0], with: "Selam Dunya")
        }
        // 2) Açıklama (PDFKit)
        let note = PDFAnnotation(bounds: CGRect(x: 10, y: 10, width: 20, height: 20), forType: .text, withProperties: nil)
        note.contents = "not"
        w.document.page(at: 0)!.addAnnotation(note)
        w.commitDocumentChange("Not ekle")
        // 3) Sayfa döndürme
        w.rotate([0], by: 90)
        XCTAssertEqual(w.changes, ["Metni düzenle", "Not ekle", "Sayfayı sağa döndür"])
        XCTAssertTrue(w.isDirty)
        XCTAssertEqual(w.document.page(at: 0)!.rotation, 90)

        w.undo()
        XCTAssertEqual(w.document.page(at: 0)!.rotation, 0)
        XCTAssertEqual(w.document.page(at: 0)!.annotations.count, 1)
        w.undo()
        XCTAssertEqual(w.document.page(at: 0)!.annotations.count, 0)
        XCTAssertTrue(w.document.string!.contains("Selam Dunya"))
        w.undo()
        XCTAssertTrue(w.document.string!.contains("Merhaba Dunya"))
        XCTAssertFalse(w.isDirty)
        XCTAssertEqual(w.redoLabel, "Metni düzenle")
        w.redo(); w.redo()
        XCTAssertEqual(w.document.page(at: 0)!.annotations.count, 1)
        XCTAssertTrue(w.document.string!.contains("Selam Dunya"))
        // Yeni işlem ileri geçmişi siler.
        w.rotate([0], by: -90)
        XCTAssertFalse(w.canRedo)
        XCTAssertEqual(w.document.page(at: 0)!.rotation, 270)
    }

    func testPageOperations() throws {
        let w = try PDFWorkingCopy(data: try threePages(), sourceURL: src)
        XCTAssertEqual(pageTexts(w), ["Bir", "Iki", "Uc"])
        w.movePages(IndexSet(integer: 2), to: 0)
        XCTAssertEqual(pageTexts(w), ["Uc", "Bir", "Iki"])
        w.movePages(IndexSet([0, 1]), to: 3)
        XCTAssertEqual(pageTexts(w), ["Iki", "Uc", "Bir"])
        w.duplicatePages([0])
        XCTAssertEqual(pageTexts(w), ["Iki", "Iki", "Uc", "Bir"])
        try w.deletePages([0, 1])
        XCTAssertEqual(pageTexts(w), ["Uc", "Bir"])
        XCTAssertThrowsError(try w.deletePages([0, 1]))
        w.insertBlankPage(after: 0)
        XCTAssertEqual(pageTexts(w), ["Uc", "", "Bir"])
        let extracted = try XCTUnwrap(w.extractPages([2, 0]))
        XCTAssertEqual(PDFDocument(data: extracted)?.pageCount, 2)
        XCTAssertEqual(w.pageCount, 3)
        for _ in 0..<6 { w.undo() }
        XCTAssertEqual(pageTexts(w), ["Bir", "Iki", "Uc"])
    }

    func testEncryptedSourceAndSaving() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let locked = dir.appendingPathComponent("gizli.pdf")
        XCTAssertTrue(PDFDocument(data: SamplePDF.make())!.write(to: locked, withOptions: [.userPasswordOption: "abc", .ownerPasswordOption: "abc"]))
        let original = try Data(contentsOf: locked)

        XCTAssertThrowsError(try PDFWorkingCopy(url: locked)) { XCTAssertEqual($0 as? PDFEditError, .passwordRequired) }
        XCTAssertThrowsError(try PDFWorkingCopy(url: locked, password: "x")) { XCTAssertEqual($0 as? PDFEditError, .wrongPassword) }
        let w = try PDFWorkingCopy(url: locked, password: "abc")
        XCTAssertTrue(w.wasEncrypted)
        XCTAssertFalse(w.document.isEncrypted)

        var m = w.metadata
        m.title = "Rapor"; m.author = "Ayşe"; m.keywords = "a, b"
        w.setMetadata(m)
        XCTAssertEqual(w.metadata.title, "Rapor")
        XCTAssertEqual(w.metadata.keywords, "a, b")

        let plain = dir.appendingPathComponent("acik.pdf")
        try w.write(to: plain)
        XCTAssertFalse(PDFDocument(url: plain)!.isEncrypted)
        XCTAssertEqual(PDFDocument(url: plain)!.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String, "Ayşe")
        let again = dir.appendingPathComponent("yine-gizli.pdf")
        try w.write(to: again, password: "yeni")
        let reopened = PDFDocument(url: again)!
        XCTAssertTrue(reopened.isLocked)
        XCTAssertTrue(reopened.unlock(withPassword: "yeni"))
        w.markSaved()
        XCTAssertFalse(w.isDirty)
        // Kaynak dosyaya dokunulmadı.
        XCTAssertEqual(try Data(contentsOf: locked), original)
    }

    func testFlattenAnnotations() throws {
        let w = try PDFWorkingCopy(data: SamplePDF.make(), sourceURL: src)
        let box = PDFAnnotation(bounds: CGRect(x: 300, y: 300, width: 100, height: 100), forType: .square, withProperties: nil)
        box.color = .red
        box.border = PDFBorder(); box.border?.lineWidth = 6
        w.document.page(at: 0)!.addAnnotation(box)
        w.commitDocumentChange("Şekil")
        let n = try w.edit("Düzleştir") { try $0.flattenAnnotations() }
        XCTAssertEqual(n, 1)
        XCTAssertTrue(w.document.page(at: 0)!.annotations.isEmpty)
        let r = PDFEngineTests.render(w.document.page(at: 0)!)
        let p = PDFEngineTests.pixel(r, x: 301, y: 350)
        XCTAssertGreaterThan(p[0], 200); XCTAssertLessThan(p[1], 60)
    }
}
