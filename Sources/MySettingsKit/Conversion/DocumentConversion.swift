import AppKit
import ConversionKit
import Foundation
import PDFKit

/// Metin belgeleri arasında dönüşüm: docx, pages, md, rtf, rtfd, textclipping, txt,
/// html, epub ve PDF'ten metin. Ara biçim `NSAttributedString`'dir.
///
/// LibreOffice kuruluysa ve hem girdi hem çıktı onun iyi bildiği biçimlerse
/// (ör. docx → pdf) sayfa düzenini daha iyi koruduğu için o kullanılır; değilse
/// her şey macOS'un kendi okuyucu/yazıcılarıyla yapılır.
public enum DocumentConversion {
    static let officeInputs: Set<String> = ["docx", "doc", "odt", "rtf", "txt", "html"]
    static let officeOutputs: Set<String> = ["docx", "pdf", "png", "jpg"]

    public static func convert(_ input: URL, to target: String, cancel: CancellationFlag = CancellationFlag()) throws -> [URL] {
        let source = ConversionCatalog.normalizedExtension(input)
        let title = input.deletingPathExtension().lastPathComponent

        if OfficeRunner.isAvailable, officeInputs.contains(source), officeOutputs.contains(target), source != target {
            return try viaOffice(input, to: target, cancel: cancel)
        }
        let text = try read(input, cancel: cancel)
        try cancel.throwIfCancelled()
        if ["png", "jpg"].contains(target) {
            let scratch = try OutputNaming.scratchFolder()
            defer { try? FileManager.default.removeItem(at: scratch) }
            let pdf = scratch.appendingPathComponent(title).appendingPathExtension("pdf")
            try writePDF(text, title: title, to: pdf, cancel: cancel)
            return try PDFPageTools.renderPages(pdf, format: target, dpi: 200,
                                                outputFolder: input.deletingLastPathComponent(), cancel: cancel)
        }
        return [try write(text, title: title, as: target, next: input, cancel: cancel)]
    }

    // MARK: Okuma

    /// Desteklenen her metin belgesini biçimli metne çevirir.
    public static func read(_ url: URL, cancel: CancellationFlag = CancellationFlag()) throws -> NSAttributedString {
        let ext = ConversionCatalog.normalizedExtension(url)
        let name = url.lastPathComponent
        func system(_ type: NSAttributedString.DocumentType) throws -> NSAttributedString {
            do { return try NSAttributedString(url: url, options: [.documentType: type], documentAttributes: nil) }
            catch { throw ConversionError.badInput("\(name) okunamadı: \(error.localizedDescription)") }
        }
        switch ext {
        case "docx": return try system(.officeOpenXML)
        case "doc": return try system(.docFormat)
        case "odt": return try system(.openDocument)
        case "rtf": return try system(.rtf)
        case "rtfd": return try system(.rtfd)
        case "html": return try RichText.fromHTML(Data(contentsOf: url), baseURL: url)
        case "txt", "csv", "tsv": return plain(TextDecoding.string(from: try Data(contentsOf: url)))
        case "md":
            let markdown = TextDecoding.string(from: try Data(contentsOf: url))
            let folder = url.deletingLastPathComponent()
            let html = MarkdownHTML.document(markdown, title: url.deletingPathExtension().lastPathComponent, image: { src in
                MarkdownExport.localImage(src, in: folder).flatMap(MarkdownExport.dataURI)
            })
            return try RichText.fromHTML(Data(html.utf8), baseURL: folder)
        case "textclipping": return try textClipping(url)
        case "epub": return try EPUBFile.read(url, cancel: cancel)
        case "pages": return try PagesFile.read(url, cancel: cancel)
        case "pdf": return try pdfText(url, cancel: cancel)
        default: throw ConversionError.notSupported("\(name) bir metin belgesi olarak okunamıyor.")
        }
    }

    static func plain(_ string: String) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [.font: NSFont(name: "Helvetica", size: 12) ?? .systemFont(ofSize: 12)])
    }

    /// Finder metin kırpıntısı: içinde RTF, HTML ya da düz metin bulunan bir özellik listesi.
    static func textClipping(_ url: URL) throws -> NSAttributedString {
        let invalid = ConversionError.badInput("\(url.lastPathComponent) okunamadı.")
        guard let plist = try? PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any],
              let items = plist["UTI-Data"] as? [String: Any] else { throw invalid }
        func data(_ key: String) -> Data? {
            if let value = items[key] as? Data { return value }
            if let value = items[key] as? String { return Data(value.utf8) }
            return nil
        }
        if let rtf = data("public.rtf"), let text = try? NSAttributedString(data: rtf, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil) {
            return text
        }
        if let html = data("public.html") { return try RichText.fromHTML(html, baseURL: nil) }
        if let text = data("public.utf8-plain-text") ?? data("public.utf16-plain-text").flatMap({ String(data: $0, encoding: .utf16).map { Data($0.utf8) } }) {
            return plain(String(decoding: text, as: UTF8.self))
        }
        throw invalid
    }

    /// PDF'in metin katmanı; sayfalar arasına boş satır konur. Taranmış PDF'lerde metin yoktur.
    static func pdfText(_ url: URL, cancel: CancellationFlag) throws -> NSAttributedString {
        guard let document = PDFDocument(url: url) else { throw ConversionError.badInput("\(url.lastPathComponent) açılamadı.") }
        if document.isLocked { throw ConversionError.badInput("\(url.lastPathComponent) parolalı. Önce PDF Merkezi'nde parolasını kaldırın.") }
        let result = NSMutableAttributedString()
        for index in 0..<document.pageCount {
            try cancel.throwIfCancelled()
            guard let page = document.page(at: index)?.attributedString, page.length > 0 else { continue }
            if result.length > 0 { result.append(plain("\n\n")) }
            result.append(page)
        }
        guard result.string.contains(where: { !$0.isWhitespace }) else {
            throw ConversionError.badInput("\(url.lastPathComponent) içinde metin yok (taranmış olabilir). Önce Metin Araçları ile metni tanıtın (OCR).")
        }
        return result
    }

    // MARK: Yazma

    /// Biçimli metni istenen biçimde `next` dosyasının yanına, çakışmasız adla yazar.
    public static func write(_ text: NSAttributedString, title: String, as target: String, next input: URL,
                             cancel: CancellationFlag = CancellationFlag()) throws -> URL {
        let scratch = try OutputNaming.scratchFolder()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let planned = OutputNaming.freeURL(for: input, extension: target)
        let staged = scratch.appendingPathComponent(planned.lastPathComponent)
        let range = NSRange(location: 0, length: text.length)
        switch target {
        case "docx":
            try text.data(from: range, documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML]).write(to: staged)
        case "odt":
            try text.data(from: range, documentAttributes: [.documentType: NSAttributedString.DocumentType.openDocument]).write(to: staged)
        case "rtf":
            try text.data(from: range, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]).write(to: staged)
        case "txt": try Data(RichText.plainText(text).utf8).write(to: staged)
        case "md": try Data(RichText.markdown(text).utf8).write(to: staged)
        case "html":
            let page = RichText.xhtml(text, title: title)
                .replacingOccurrences(of: #"<?xml version="1.0" encoding="UTF-8"?>"# + "\n", with: "")
            try Data(page.utf8).write(to: staged)
        case "epub": try EPUBFile.write(text, title: title, to: staged, cancel: cancel)
        case "pages": try PagesFile.data(from: text, cancel: cancel).write(to: staged)
        case "pdf": try writePDF(text, title: title, to: staged, cancel: cancel)
        default: throw ConversionError.notSupported("\(target.uppercased()) biçiminde belge yazılamıyor.")
        }
        try OutputNaming.checkOutputs([staged])
        return try OutputNaming.move(staged, into: planned.deletingLastPathComponent())
    }

    /// Biçimli metni A4 PDF'e çevirir (WebKit ile, tarayıcıda yazdırır gibi).
    static func writePDF(_ text: NSAttributedString, title: String, to output: URL, cancel: CancellationFlag) throws {
        let scratch = try OutputNaming.scratchFolder()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let page = scratch.appendingPathComponent("page.html")
        let html = RichText.xhtml(text, title: title)
            .replacingOccurrences(of: #"<?xml version="1.0" encoding="UTF-8"?>"# + "\n", with: "")
        try Data(html.utf8).write(to: page)
        try HTMLToPDF.render(page, to: output, cancel: cancel)
    }

    // MARK: LibreOffice

    /// LibreOffice ile dönüştürür; png/jpg için önce PDF üretir, sonra sayfaları çizer.
    static func viaOffice(_ input: URL, to target: String, importFilter: String? = nil,
                          cancel: CancellationFlag) throws -> [URL] {
        let scratch = try OutputNaming.scratchFolder()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let pages = ["png", "jpg"].contains(target)
        let produced = try OfficeRunner.convert(input, to: pages ? "pdf" : officeTarget(target), importFilter: importFilter,
                                                in: scratch.appendingPathComponent("out", isDirectory: true), cancel: cancel)
        try OutputNaming.checkOutputs([produced])
        if pages {
            let named = scratch.appendingPathComponent(input.deletingPathExtension().lastPathComponent).appendingPathExtension("pdf")
            try FileManager.default.moveItem(at: produced, to: named)
            return try PDFPageTools.renderPages(named, format: target, dpi: 200,
                                                outputFolder: input.deletingLastPathComponent(), cancel: cancel)
        }
        let planned = OutputNaming.freeURL(for: input, extension: target)
        let renamed = scratch.appendingPathComponent(planned.lastPathComponent)
        try FileManager.default.moveItem(at: produced, to: renamed)
        return [try OutputNaming.move(renamed, into: planned.deletingLastPathComponent())]
    }

    /// LibreOffice `--convert-to` değeri. CSV/TSV için süzgeç seçenekleri: ayraç, tırnak ("),
    /// UTF-8 (76), ilk satır, biçim yok, dil yok; yalnızca gereken alanlar tırnaklanır,
    /// hücreler göründüğü gibi yazılır, formül yerine değer.
    static func officeTarget(_ target: String) -> String {
        let options = "34,76,1,,0,false,true,true,false,false"
        switch target {
        case "csv": return "csv:Text - txt - csv (StarCalc):44,\(options)"
        case "tsv": return "tsv:Text - txt - csv (StarCalc):9,\(options)"
        default: return target
        }
    }
}
