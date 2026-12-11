import ConversionKit
import Foundation
import PDFKit

/// Dosya türleri (çarklar, bilgi penceresi ve dönüştürme için).
public enum FileKind: String, CaseIterable, Sendable {
    case image, video, audio, pdf, document, presentation, spreadsheet, ebook, subtitle, archive, other

    public static func of(_ url: URL) -> FileKind {
        switch ConversionCatalog.normalizedExtension(url) {
        case "jpg", "png", "webp", "heic", "tiff", "avif", "bmp", "svg": return .image
        case "mp4", "mov", "mkv", "webm", "avi", "wmv", "m4v", "gif": return .video
        case "mp3", "m4a", "wav", "flac", "ogg", "opus", "aiff", "wma", "aac": return .audio
        case "pdf": return .pdf
        case "doc", "docx", "pages", "md", "txt", "rtf", "rtfd", "textclipping", "html", "odt": return .document
        case "ppt", "pptx", "key": return .presentation
        case "xlsx", "xls", "ods", "csv", "tsv", "numbers": return .spreadsheet
        case "epub": return .ebook
        case "srt", "vtt": return .subtitle
        case "zip", "tar", "gz", "rar": return .archive
        default: return .other
        }
    }
}

/// Hangi dosyanın neye dönüştürülebileceği ve dönüştürmenin kendisi.
public enum ConversionCatalog {
    static let documentTargets = ["docx", "pages", "pdf", "txt", "md", "html", "epub", "png", "jpg"]

    /// Kaynak uzantı → hedefler (çarktaki sırayla).
    public static let targets: [String: [String]] = {
        var table: [String: [String]] = [:]
        for format in ImageFormat.convertibleSources { table[format.rawValue] = format.conversionTargets }
        for ext in MediaConverter.audioFormats + MediaConverter.videoFormats { table[ext] = MediaConverter.targets(for: ext) }
        for ext in ArchiveTools.formats { table[ext] = ArchiveTools.targets(for: ext) }
        for ext in ["srt", "vtt"] { table[ext] = SubtitleText.targets(for: ext) }
        for ext in ["docx", "pages", "md", "rtf", "rtfd", "textclipping", "txt"] {
            table[ext] = documentTargets.filter { $0 != ext }
        }
        table["txt"] = ["docx", "pages", "pdf", "md", "html", "epub", "jpg", "png"]
        table["html"] = ["pdf"]
        table["epub"] = ["pdf", "docx", "pages", "txt", "md", "html"]
        table["pdf"] = ["docx", "pages", "pptx", "xlsx", "jpg", "png", "epub", "txt", "md"]
        table["ppt"] = ["pdf", "jpg", "png"]
        table["pptx"] = ["pdf", "jpg", "png"]
        table["xlsx"] = ["ods", "csv", "tsv", "pdf"]
        table["xls"] = ["xlsx", "ods", "csv", "tsv", "pdf"]
        table["ods"] = ["xlsx", "csv", "tsv", "pdf"]
        table["csv"] = ["xlsx", "ods", "tsv", "pdf"]
        table["tsv"] = ["xlsx", "ods", "csv", "pdf"]
        return table
    }()

    public static func normalizedExtension(_ url: URL) -> String { normalizedExtension(url.pathExtension) }

    public static func normalizedExtension(_ ext: String) -> String {
        let ext = ext.lowercased()
        return ["jpeg": "jpg", "jpe": "jpg", "tif": "tiff", "heif": "heic", "aif": "aiff", "markdown": "md",
                "htm": "html", "gzip": "gz", "tgz": "gz"][ext] ?? ext
    }

    /// Seçili dosyaların hepsine uygulanabilen hedefler. Sıradan klasörler dönüştürülemez
    /// (.rtfd ve .pages paketleri klasör olsa da belgedir).
    public static func targets(for inputs: [URL]) -> [String] {
        guard let first = inputs.first else { return [] }
        let isPlainFolder = { (url: URL) in
            (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                && !["rtfd", "pages"].contains(normalizedExtension(url))
        }
        guard !inputs.contains(where: isPlainFolder) else { return [] }
        let lists = inputs.map { targets[normalizedExtension($0)] ?? [] }
        return (targets[normalizedExtension(first)] ?? []).filter { target in lists.allSatisfy { $0.contains(target) } }
    }

    /// Bu dönüşüm LibreOffice gerektiriyor mu (kurulu değilse kullanıcıya söylemek için)?
    public static func needsOffice(_ input: URL, to target: String) -> Bool {
        let source = normalizedExtension(input)
        switch FileKind.of(input) {
        case .presentation: return true
        case .spreadsheet: return !(["csv", "tsv"].contains(source) && ["csv", "tsv", "pdf"].contains(target))
        case .pdf: return ["pptx", "xlsx"].contains(target)
        default: return false
        }
    }

    /// Tek dosyayı dönüştürür; çıktılar girdinin yanına, var olan dosyaların üzerine yazmadan konur.
    public static func convert(_ input: URL, to requested: String, cancel: CancellationFlag = CancellationFlag(),
                               progress: ((Double?) -> Void)? = nil) throws -> [URL] {
        try cancel.throwIfCancelled()
        guard FileManager.default.fileExists(atPath: input.path) else {
            throw ConversionError.badInput("\(input.lastPathComponent) bulunamadı.")
        }
        let target = normalizedExtension(requested)
        let source = normalizedExtension(input)
        guard targets[source]?.contains(target) == true else {
            throw ConversionError.notSupported("\(input.pathExtension.uppercased()) → \(target.uppercased()) dönüşümü desteklenmiyor.")
        }
        if needsOffice(input, to: target), !OfficeRunner.isAvailable { throw ConversionError.toolMissing("LibreOffice") }

        switch FileKind.of(input) {
        case .image:
            return [try ImageConversion.convert(input, to: target, cancel: cancel)]
        case .audio, .video:
            return [try MediaConverter.convert(input, to: target, cancel: cancel, progress: progress)]
        case .archive:
            return [try ArchiveTools.convert(input, to: target, cancel: cancel)]
        case .subtitle:
            return [try SubtitleText.convert(input, to: target)]
        case .presentation:
            return try DocumentConversion.viaOffice(input, to: target, cancel: cancel)
        case .spreadsheet:
            return try Spreadsheet.convert(input, to: target, cancel: cancel)
        case .pdf:
            switch target {
            case "png", "jpg": return try PDFPageTools.renderPages(input, format: target, dpi: 200, cancel: cancel,
                                                                   progress: { progress?($0) })
            case "pptx": return try DocumentConversion.viaOffice(input, to: "pptx", importFilter: "impress_pdf_import", cancel: cancel)
            case "xlsx": return try Spreadsheet.fromPDF(input, cancel: cancel)
            default: return try DocumentConversion.convert(input, to: target, cancel: cancel)
            }
        case .document where source == "html" && target == "pdf":
            let planned = OutputNaming.freeURL(for: input, extension: "pdf")
            let scratch = try OutputNaming.scratchFolder()
            defer { try? FileManager.default.removeItem(at: scratch) }
            let staged = scratch.appendingPathComponent(planned.lastPathComponent)
            try HTMLToPDF.render(input, to: staged, cancel: cancel)
            return [try OutputNaming.move(staged, into: planned.deletingLastPathComponent())]
        case .document, .ebook:
            return try DocumentConversion.convert(input, to: target, cancel: cancel)
        case .other:
            throw ConversionError.notSupported("\(input.lastPathComponent) dönüştürülemiyor.")
        }
    }
}

/// Tablolar: CSV ↔ TSV ve CSV/TSV → PDF kendi kodumuzla; Excel ve OpenDocument biçimleri LibreOffice ile.
enum Spreadsheet {
    static func convert(_ input: URL, to target: String, cancel: CancellationFlag) throws -> [URL] {
        let source = ConversionCatalog.normalizedExtension(input)
        if ["csv", "tsv"].contains(source) && ["csv", "tsv", "pdf"].contains(target) {
            // LibreOffice kuruluysa PDF'i o daha iyi sayfalar (geniş tablolar, sütun genişlikleri).
            if target == "pdf", OfficeRunner.isAvailable { return try DocumentConversion.viaOffice(input, to: "pdf", cancel: cancel) }
            let rows = parse(TextDecoding.string(from: try Data(contentsOf: input)), separator: source == "tsv" ? "\t" : ",")
            if target == "pdf" {
                let body = "<table>\n" + rows.map { row in
                    "<tr>" + row.map { "<td>\(RichText.escape($0))</td>" }.joined() + "</tr>"
                }.joined(separator: "\n") + "\n</table>\n"
                let scratch = try OutputNaming.scratchFolder()
                defer { try? FileManager.default.removeItem(at: scratch) }
                let page = scratch.appendingPathComponent("table.html")
                try Data(RichText.page(title: input.deletingPathExtension().lastPathComponent, body: body)
                    .replacingOccurrences(of: #"<?xml version="1.0" encoding="UTF-8"?>"# + "\n", with: "").utf8).write(to: page)
                let planned = OutputNaming.freeURL(for: input, extension: "pdf")
                let staged = scratch.appendingPathComponent(planned.lastPathComponent)
                try HTMLToPDF.render(page, to: staged, cancel: cancel)
                return [try OutputNaming.move(staged, into: planned.deletingLastPathComponent())]
            }
            let text = format(rows, separator: target == "tsv" ? "\t" : ",")
            return [try TextDecoding.publish(text, for: input, extension: target)]
        }
        return try DocumentConversion.viaOffice(input, to: target, cancel: cancel)
    }

    /// PDF'teki metin satırlarını tabloya çevirir: sütunlar sekme ya da en az iki boşlukla ayrılmış sayılır.
    static func fromPDF(_ input: URL, cancel: CancellationFlag) throws -> [URL] {
        let text = try DocumentConversion.pdfText(input, cancel: cancel).string
        let rows = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { $0.replacingOccurrences(of: " {2,}", with: "\t", options: .regularExpression).components(separatedBy: "\t") }
        let scratch = try OutputNaming.scratchFolder()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let csv = scratch.appendingPathComponent(input.deletingPathExtension().lastPathComponent).appendingPathExtension("csv")
        try Data(format(rows, separator: ",").utf8).write(to: csv)
        let produced = try DocumentConversion.viaOffice(csv, to: "xlsx", cancel: cancel)
        // viaOffice çıktıyı geçici CSV'nin yanına koydu; asıl PDF'in yanına taşı.
        return try produced.map { try OutputNaming.move($0, into: input.deletingLastPathComponent()) }
    }

    /// RFC 4180 CSV (tırnaklı alanlar, alan içinde satır sonu ve "" kaçışı).
    static func parse(_ text: String, separator: Character) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], field = ""
        var quoted = false, iterator = Array(text.replacingOccurrences(of: "\r\n", with: "\n")).makeIterator()
        var pending: Character? = nil
        while let c = pending ?? iterator.next() {
            pending = nil
            if quoted {
                if c == "\"" {
                    if let next = iterator.next() {
                        if next == "\"" { field.append("\"") } else { quoted = false; pending = next }
                    } else { quoted = false }
                } else { field.append(c) }
            } else if c == "\"" && field.isEmpty {
                quoted = true
            } else if c == separator {
                row.append(field); field = ""
            } else if c == "\n" || c == "\r" {
                row.append(field); field = ""; rows.append(row); row = []
            } else {
                field.append(c)
            }
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows
    }

    static func format(_ rows: [[String]], separator: String) -> String {
        rows.map { row in
            row.map { value in
                let needsQuotes = value.contains(separator) || value.contains("\"") || value.contains("\n")
                return needsQuotes ? "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : value
            }.joined(separator: separator)
        }.joined(separator: "\n") + "\n"
    }
}
