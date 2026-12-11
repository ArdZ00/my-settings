import AppKit
import ConversionKit
import Foundation

/// EPUB 3 kitap okuma ve yazma.
public enum EPUBFile {
    // MARK: Okuma

    /// Kitabın bölümlerini okuma sırasıyla tek bir biçimli metinde birleştirir.
    public static func read(_ url: URL, cancel: CancellationFlag = CancellationFlag()) throws -> NSAttributedString {
        let scratch = try OutputNaming.scratchFolder()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let root = scratch.appendingPathComponent("book", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        do {
            try ToolProcess.run(URL(fileURLWithPath: "/usr/bin/bsdtar"),
                                ["-x", "-f", url.path, "-C", root.path, "--no-same-owner"], cancel: cancel)
        } catch ConversionError.cancelled {
            throw ConversionError.cancelled
        } catch {
            throw ConversionError.badInput("\(url.lastPathComponent) açılamadı; geçerli bir EPUB değil.")
        }
        let chapters = try readingOrder(in: root, name: url.lastPathComponent)
        let result = NSMutableAttributedString()
        for chapter in chapters {
            try cancel.throwIfCancelled()
            guard let data = try? Data(contentsOf: chapter) else { continue }
            let text = try RichText.fromHTML(data, baseURL: chapter)
            if result.length > 0, !result.string.hasSuffix("\n") { result.append(NSAttributedString(string: "\n")) }
            result.append(text)
        }
        guard result.length > 0 else { throw ConversionError.badInput("\(url.lastPathComponent) içinde okunabilir metin yok.") }
        return result
    }

    /// container.xml → OPF → spine sırasıyla bölüm dosyaları. Kitap klasörü dışına çıkan yollar yok sayılır.
    static func readingOrder(in root: URL, name: String) throws -> [URL] {
        let invalid = ConversionError.badInput("\(name) geçerli bir EPUB değil (içerik listesi bulunamadı).")
        let container = root.appendingPathComponent("META-INF/container.xml")
        guard let containerXML = try? XMLDocument(contentsOf: container, options: [.nodeLoadExternalEntitiesNever]),
              let path = try containerXML.nodes(forXPath: "//*[local-name()='rootfile']/@full-path").first?.stringValue
        else { throw invalid }
        let opf = root.appendingPathComponent(path).standardizedFileURL
        guard opf.path.hasPrefix(root.standardizedFileURL.path),
              let package = try? XMLDocument(contentsOf: opf, options: [.nodeLoadExternalEntitiesNever]) else { throw invalid }
        var manifest: [String: String] = [:]
        for item in try package.nodes(forXPath: "//*[local-name()='manifest']/*[local-name()='item']") {
            guard let element = item as? XMLElement, let id = element.attribute(forName: "id")?.stringValue,
                  let href = element.attribute(forName: "href")?.stringValue else { continue }
            manifest[id] = href
        }
        let base = opf.deletingLastPathComponent()
        let order = try package.nodes(forXPath: "//*[local-name()='spine']/*[local-name()='itemref']/@idref").compactMap(\.stringValue)
        let files = order.compactMap { manifest[$0] }.compactMap { href -> URL? in
            let decoded = href.removingPercentEncoding ?? href
            let url = base.appendingPathComponent(decoded.components(separatedBy: "#")[0]).standardizedFileURL
            return url.path.hasPrefix(root.standardizedFileURL.path) ? url : nil
        }
        guard !files.isEmpty else { throw invalid }
        return files
    }

    // MARK: Yazma

    /// Biçimli metinden EPUB 3 kitabı oluşturur ve `output` konumuna yazar.
    public static func write(_ text: NSAttributedString, title: String, to output: URL,
                             cancel: CancellationFlag = CancellationFlag()) throws {
        let scratch = try OutputNaming.scratchFolder()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let book = scratch.appendingPathComponent("book", isDirectory: true)
        let content = book.appendingPathComponent("OEBPS", isDirectory: true)
        let images = content.appendingPathComponent("images", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: book.appendingPathComponent("META-INF"), withIntermediateDirectories: true)
        try fm.createDirectory(at: images, withIntermediateDirectories: true)

        var imageItems: [(href: String, type: String)] = []
        let chapter = RichText.xhtml(text, title: title) { data, name in
            let ext = (name as NSString).pathExtension.lowercased()
            let type = ["jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "svg": "image/svg+xml",
                        "webp": "image/webp", "png": "image/png"][ext]
            // EPUB okuyucularının desteklediği biçimler doğrudan; diğerleri PNG'ye çevrilir.
            var bytes = data, finalExt = ext, finalType = type
            if type == nil {
                guard let image = NSImage(data: data), let tiff = image.tiffRepresentation,
                      let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return nil }
                bytes = png; finalExt = "png"; finalType = "image/png"
            }
            let href = "images/image\(imageItems.count + 1).\(finalExt)"
            guard (try? bytes.write(to: content.appendingPathComponent(href))) != nil else { return nil }
            imageItems.append((href, finalType!))
            return href
        }
        try cancel.throwIfCancelled()
        try Data(chapter.utf8).write(to: content.appendingPathComponent("chapter.xhtml"))

        let escapedTitle = RichText.escape(title)
        let nav = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" lang="tr">
        <head><meta charset="UTF-8"/><title>\(escapedTitle)</title></head>
        <body><nav epub:type="toc" id="toc"><ol><li><a href="chapter.xhtml">\(escapedTitle)</a></li></ol></nav></body>
        </html>
        """
        try Data(nav.utf8).write(to: content.appendingPathComponent("nav.xhtml"))

        let modified = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        let manifestImages = imageItems.enumerated().map { index, item in
            #"<item id="img\#(index + 1)" href="\#(item.href)" media-type="\#(item.type)"/>"#
        }.joined(separator: "\n    ")
        let opf = """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="book-id" xml:lang="tr">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="book-id">urn:uuid:\(UUID().uuidString.lowercased())</dc:identifier>
            <dc:title>\(escapedTitle)</dc:title>
            <dc:language>tr</dc:language>
            <meta property="dcterms:modified">\(modified)</meta>
          </metadata>
          <manifest>
            <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
            <item id="chapter" href="chapter.xhtml" media-type="application/xhtml+xml"/>
            \(manifestImages)
          </manifest>
          <spine>
            <itemref idref="chapter"/>
          </spine>
        </package>
        """
        try Data(opf.utf8).write(to: content.appendingPathComponent("content.opf"))
        let container = """
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
        </container>
        """
        try Data(container.utf8).write(to: book.appendingPathComponent("META-INF/container.xml"))
        try Data("application/epub+zip".utf8).write(to: book.appendingPathComponent("mimetype"))

        // "mimetype" sıkıştırılmadan ve ilk sırada olmalıdır (EPUB kuralı).
        let zip = URL(fileURLWithPath: "/usr/bin/zip")
        let archive = scratch.appendingPathComponent("book.epub")
        try ToolProcess.run(zip, ["-X", "-0", "-q", archive.path, "mimetype"], workingDirectory: book, cancel: cancel)
        try ToolProcess.run(zip, ["-X", "-r", "-9", "-q", "-D", archive.path, "META-INF", "OEBPS"], workingDirectory: book, cancel: cancel)
        try fm.moveItem(at: archive, to: output)
    }
}
