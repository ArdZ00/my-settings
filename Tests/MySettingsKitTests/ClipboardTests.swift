import XCTest
import AppKit
@testable import MySettingsKit

final class ClipboardHistoryTests: XCTestCase {
    func text(_ s: String, pinned: Bool = false) -> ClipItem {
        var item = ClipItem(kind: .text, text: s, digest: ClipContent(kind: .text, text: s).digest)
        item.pinned = pinned
        return item
    }

    func testLimitDedupeAndPinning() {
        var h = ClipboardHistory(limit: 3)
        for s in ["a", "b", "c"] { h.add(text(s)) }
        XCTAssertEqual(h.items.map(\.text), ["c", "b", "a"])
        // Aynı içerik en üste taşınır, kimliği korunur, yeni kayıt açılmaz.
        let idA = h.items[2].id
        h.add(text("a"))
        XCTAssertEqual(h.items.map(\.text), ["a", "c", "b"])
        XCTAssertEqual(h.items[0].id, idA)
        // Sabitlenen sınıra sayılmaz ve silinmez.
        h.togglePin(idA)
        let removed = h.add(text("d")) + h.add(text("e")) + h.add(text("f"))
        XCTAssertEqual(removed.map(\.text), ["b", "c"])
        XCTAssertEqual(h.pinned.map(\.text), ["a"])
        XCTAssertEqual(h.recent.map(\.text), ["f", "e", "d"])
        // Sabitlenmiş içerik tekrar kopyalanınca sabit kalır.
        h.add(text("a"))
        XCTAssertTrue(h.items[0].pinned)
        // Sınırı düşürmek eskileri çıkarır.
        XCTAssertEqual(h.setLimit(1).map(\.text), ["e", "d"])
        XCTAssertEqual(h.items.map(\.text), ["a", "f"])
        // Temizle: sabitler korunabilir.
        var h2 = h
        XCTAssertEqual(h2.clear(keepPinned: true).map(\.text), ["f"])
        XCTAssertEqual(h2.items.map(\.text), ["a"])
        XCTAssertEqual(h.clear(keepPinned: false).count, 2)
        XCTAssertTrue(h.items.isEmpty)
    }

    func testTouchAndRemove() {
        var h = ClipboardHistory(limit: 10)
        for s in ["a", "b", "c"] { h.add(text(s)) }
        h.touch(h.items[2].id)
        XCTAssertEqual(h.items.map(\.text), ["a", "c", "b"])
        XCTAssertEqual(h.remove(h.items[1].id)?.text, "c")
        XCTAssertNil(h.remove(UUID()))
    }

    func testTurkishSearch() {
        var h = ClipboardHistory(limit: 10)
        h.add(text("İstanbul'da toplantı"))
        h.add(text("Şirket adresi: Çankaya"))
        h.add(ClipItem(kind: .files, files: ["/Users/x/Rapor Ağustos.pdf"], sourceApp: "Finder", digest: "f"))
        h.add(ClipItem(kind: .image, imageFile: "x.png", digest: "i"))
        XCTAssertEqual(h.search("istanbul").count, 1)
        XCTAssertEqual(h.search("TOPLANTI").count, 1)
        XCTAssertEqual(h.search("sirket cankaya").map(\.text), ["Şirket adresi: Çankaya"])
        XCTAssertEqual(h.search("agustos").first?.kind, .files)
        XCTAssertEqual(h.search("finder").count, 1)
        XCTAssertEqual(h.search("görsel").first?.kind, .image)
        XCTAssertEqual(h.search("  ").count, 4)
        XCTAssertTrue(h.search("yok").isEmpty)
    }

    func testTitles() {
        XCTAssertEqual(text("  ilk\nikinci\n\nüçüncü\ndördüncü ").title, "ilk ⏎ ikinci ⏎ üçüncü")
        XCTAssertEqual(ClipItem(kind: .files, files: ["/a/1.txt", "/a/2.txt", "/a/3.txt", "/a/4.txt"], digest: "").title, "1.txt, 2.txt ve 2 dosya daha")
        XCTAssertEqual(ClipItem(kind: .image, imageWidth: 10, imageHeight: 20, digest: "").title, "Görsel 10 × 20")
    }

    func testPrivacy() {
        let ignored = Set(ClipboardPrivacy.defaultIgnoredApps)
        XCTAssertEqual(ClipboardPrivacy.reasonToSkip(types: ["public.utf8-plain-text", "org.nspasteboard.ConcealedType"],
                                                     sourceBundleID: "com.apple.Safari", ignoredApps: ignored, secureInput: false), .concealed)
        XCTAssertEqual(ClipboardPrivacy.reasonToSkip(types: ["public.utf8-plain-text", "org.nspasteboard.TransientType"],
                                                     sourceBundleID: nil, ignoredApps: ignored, secureInput: false), .concealed)
        XCTAssertEqual(ClipboardPrivacy.reasonToSkip(types: ["public.utf8-plain-text"], sourceBundleID: "com.1password.1password",
                                                     ignoredApps: ignored, secureInput: false), .ignoredApp)
        XCTAssertEqual(ClipboardPrivacy.reasonToSkip(types: ["public.utf8-plain-text"], sourceBundleID: "com.apple.Safari",
                                                     ignoredApps: ignored, secureInput: true), .secureInput)
        XCTAssertNil(ClipboardPrivacy.reasonToSkip(types: ["public.utf8-plain-text"], sourceBundleID: "com.apple.Safari",
                                                   ignoredApps: ignored, secureInput: false))
        XCTAssertEqual(ClipboardPrivacy.reasonToSkip(types: [], sourceBundleID: nil, ignoredApps: [], secureInput: false), .empty)
    }
}

final class ClipboardIOTests: XCTestCase {
    var board: NSPasteboard!
    var folder: URL!

    override func setUp() {
        board = NSPasteboard(name: NSPasteboard.Name("MySettingsTest-\(UUID().uuidString)"))
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }
    override func tearDown() {
        board.releaseGlobally()
        try? FileManager.default.removeItem(at: folder)
    }

    func pngImage(_ w: Int, _ h: Int) -> Data {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        return ImageFileWriter.pngData(ctx.makeImage()!)!
    }

    func testReadTextRTFFilesImages() throws {
        // Biçimli metin
        board.clearContents()
        let rtf = try NSAttributedString(string: "Kalın yazı", attributes: [.font: NSFont.boldSystemFont(ofSize: 12)])
            .data(from: NSRange(location: 0, length: 10), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        board.declareTypes([.rtf, .string], owner: nil)
        board.setData(rtf, forType: .rtf)
        board.setString("Kalın yazı", forType: .string)
        var (content, reason) = ClipboardIO.read(board, includeImages: true)
        XCTAssertNil(reason)
        XCTAssertEqual(content?.kind, .text)
        XCTAssertEqual(content?.text, "Kalın yazı")
        XCTAssertNotNil(content?.rtf)

        // Dosyalar (Finder ayrıca simge görseli de koyar; dosya öncelikli)
        board.clearContents()
        board.writeObjects([URL(fileURLWithPath: "/tmp/a.txt") as NSURL, URL(fileURLWithPath: "/tmp/b.txt") as NSURL])
        board.setData(pngImage(4, 4), forType: .png)
        (content, _) = ClipboardIO.read(board, includeImages: true)
        XCTAssertEqual(content?.kind, .files)
        XCTAssertEqual(content?.files, ["/tmp/a.txt", "/tmp/b.txt"])

        // TIFF görsel → PNG'ye çevrilir
        board.clearContents()
        let tiff = NSImage(data: pngImage(30, 20))!.tiffRepresentation!
        board.setData(tiff, forType: .tiff)
        (content, _) = ClipboardIO.read(board, includeImages: true)
        XCTAssertEqual(content?.kind, .image)
        XCTAssertEqual(content?.imageWidth, 30)
        XCTAssertEqual(content?.imageHeight, 20)
        XCTAssertEqual(content?.png?.prefix(4), Data([0x89, 0x50, 0x4E, 0x47]))
        // Görseller kapalıysa kaydedilmez
        (content, reason) = ClipboardIO.read(board, includeImages: false)
        XCTAssertNil(content)
        XCTAssertEqual(reason, .empty)

        // Tarayıcıdan "görseli kopyala": görsel + yalnızca bağlantı → görsel
        board.clearContents()
        board.declareTypes([.png, .string], owner: nil)
        board.setData(pngImage(8, 8), forType: .png)
        board.setString("https://example.com/a.png", forType: .string)
        (content, _) = ClipboardIO.read(board, includeImages: true)
        XCTAssertEqual(content?.kind, .image)

        // Çok uzun metin kaydedilmez
        board.clearContents()
        board.setString(String(repeating: "x", count: ClipboardIO.maxTextLength + 1), forType: .string)
        (content, reason) = ClipboardIO.read(board, includeImages: true)
        XCTAssertNil(content)
        XCTAssertEqual(reason, .tooLarge)
    }

    func testStoreRoundTripAndWriteBack() throws {
        let store = ClipboardStore(folder: folder)
        var history = ClipboardHistory(limit: 2)
        let png = pngImage(12, 6)
        let image = try store.makeItem(ClipContent(kind: .image, png: png, imageWidth: 12, imageHeight: 6), sourceApp: "Önizleme", sourceBundleID: "com.apple.Preview")
        let sameImage = try store.makeItem(ClipContent(kind: .image, png: png, imageWidth: 12, imageHeight: 6), sourceApp: nil, sourceBundleID: nil)
        XCTAssertEqual(image.imageFile, sameImage.imageFile, "aynı görsel tek dosya")
        history.add(image)
        history.add(sameImage)
        XCTAssertEqual(history.items.count, 1)
        history.add(try store.makeItem(ClipContent(kind: .text, text: "Merhaba", rtf: nil), sourceApp: "Notlar", sourceBundleID: nil))
        try store.save(history)

        // İzinler: klasör 700, dosyalar 600; yedeklemeye girmez.
        let perms = { (url: URL) in (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) ?? 0 }
        XCTAssertEqual(try perms(folder), 0o700)
        XCTAssertEqual(try perms(folder.appendingPathComponent("history.json")), 0o600)
        XCTAssertEqual(try perms(store.imageURL(image)!), 0o600)
        XCTAssertEqual(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)

        let loaded = store.load(limit: 2)
        XCTAssertEqual(loaded, history)
        XCTAssertGreaterThan(store.diskUsage(), 0)

        // Geri yazma: görsel ve metin panoya doğru gider.
        XCTAssertTrue(ClipboardIO.write(loaded.items[1], imageURL: store.imageURL(loaded.items[1]), to: board))
        XCTAssertEqual(board.data(forType: .png), png)
        XCTAssertTrue(ClipboardIO.write(loaded.items[0], imageURL: nil, to: board))
        XCTAssertEqual(board.string(forType: .string), "Merhaba")

        // Sınır aşılınca çıkarılan görselin dosyası silinir.
        var h = loaded
        let removed = h.add(try store.makeItem(ClipContent(kind: .text, text: "yeni"), sourceApp: nil, sourceBundleID: nil))
        XCTAssertEqual(removed.map(\.kind), [.image])
        store.deleteFiles(of: removed, keeping: h)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.imageURL(image)!.path))

        // Dosyası kaybolan görsel kaydı yüklenirken atılır.
        h.add(image)
        try store.save(h)
        XCTAssertEqual(store.load(limit: 5).items.map(\.text), ["yeni"])

        store.wipe()
        XCTAssertTrue(store.load(limit: 5).items.isEmpty)
    }

    func testRTFWriteBackAndPlainOption() throws {
        let rtf = try NSAttributedString(string: "Biçimli").data(from: NSRange(location: 0, length: 7),
                                                                 documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        let item = ClipItem(kind: .text, text: "Biçimli", rtf: rtf, digest: "x")
        ClipboardIO.write(item, imageURL: nil, to: board)
        XCTAssertNotNil(board.data(forType: .rtf))
        XCTAssertEqual(board.string(forType: .string), "Biçimli")
        ClipboardIO.write(item, imageURL: nil, to: board, plainText: true)
        XCTAssertNil(board.data(forType: .rtf))
        XCTAssertEqual(board.string(forType: .string), "Biçimli")
    }
}
