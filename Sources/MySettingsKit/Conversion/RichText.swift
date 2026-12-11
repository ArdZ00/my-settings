import AppKit
import ConversionKit
import Foundation

/// Belge dönüşümlerinin ortak ara biçimi `NSAttributedString`'dir. Bu dosya ara biçimi
/// HTML (XHTML), Markdown ve düz metne çevirir; HTML'den okur.
public enum RichText {
    // MARK: Okuma

    /// HTML'i biçimli metne çevirir. AppKit'in HTML okuyucusu ana iş parçacığında çalışmalıdır.
    /// Uzak kaynaklar (http) yüklenmez: yalnızca `baseURL` klasöründeki dosyalar okunur.
    public static func fromHTML(_ html: Data, baseURL: URL?) throws -> NSAttributedString {
        var options: [NSAttributedString.DocumentReadingOptionKey: Any] = [
            .documentType: NSAttributedString.DocumentType.html,
            .characterEncoding: String.Encoding.utf8.rawValue,
        ]
        if let baseURL { options[.baseURL] = baseURL }
        let safe = Data(stripRemoteReferences(String(decoding: html, as: UTF8.self)).utf8)
        return try onMain {
            do { return try NSAttributedString(data: safe, options: options, documentAttributes: nil) }
            catch { throw ConversionError.badInput("HTML okunamadı: \(error.localizedDescription)") }
        }
    }

    /// `src`/`href` içindeki http(s) adreslerini (bağlantılar hariç) devre dışı bırakır.
    static func stripRemoteReferences(_ html: String) -> String {
        html.replacingOccurrences(of: #"(<(?:img|link|script|iframe|video|audio|source|object|embed)\b[^>]*?\s(?:src|href|srcset)\s*=\s*["']?)(?:https?:)?//"#,
                                  with: "$1about:blank#", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"url\(\s*["']?(?:https?:)?//[^)]*\)"#, with: "none", options: [.regularExpression, .caseInsensitive])
    }

    static func onMain<T>(_ work: () throws -> T) throws -> T {
        if Thread.isMainThread { return try work() }
        var result: Result<T, Error>!
        DispatchQueue.main.sync { result = Result { try work() } }
        return try result.get()
    }

    // MARK: Paragraf yürüyüşü

    /// Bir paragrafın biçim parçası.
    struct Run {
        var text: String
        var attributes: [NSAttributedString.Key: Any]
        var bold: Bool { (attributes[.font] as? NSFont)?.fontDescriptor.symbolicTraits.contains(.bold) ?? false }
        var italic: Bool { (attributes[.font] as? NSFont)?.fontDescriptor.symbolicTraits.contains(.italic) ?? false }
        var underline: Bool { (attributes[.underlineStyle] as? Int ?? 0) != 0 }
        var strike: Bool { (attributes[.strikethroughStyle] as? Int ?? 0) != 0 }
        var size: CGFloat? { (attributes[.font] as? NSFont)?.pointSize }
        var fontFamily: String? { (attributes[.font] as? NSFont)?.familyName }
        var link: String? {
            if let url = attributes[.link] as? URL { return url.absoluteString }
            return attributes[.link] as? String
        }
        var color: String? {
            guard let color = (attributes[.foregroundColor] as? NSColor)?.usingColorSpace(.sRGB) else { return nil }
            let hex = String(format: "#%02x%02x%02x", Int(color.redComponent * 255), Int(color.greenComponent * 255),
                             Int(color.blueComponent * 255))
            return hex == "#000000" ? nil : hex
        }
        var image: (data: Data, name: String, size: CGSize)? {
            guard let attachment = attributes[.attachment] as? NSTextAttachment else { return nil }
            return RichText.imageData(of: attachment)
        }
    }

    enum Block {
        case paragraph(runs: [Run], style: NSParagraphStyle?, list: NSTextList?)
        case table(rows: [[NSAttributedString]])
    }

    /// Biçimli metni paragraf ve tablo bloklarına ayırır.
    static func blocks(of text: NSAttributedString) -> [Block] {
        let string = text.string as NSString
        var result: [Block] = []
        var tableCells: [(table: NSTextTable, row: Int, column: Int, content: NSAttributedString)] = []
        var currentTable: NSTextTable?

        func flushTable() {
            guard let table = currentTable else { return }
            let rowCount = (tableCells.map(\.row).max() ?? -1) + 1
            let columnCount = max(table.numberOfColumns, (tableCells.map(\.column).max() ?? -1) + 1)
            var rows = Array(repeating: Array(repeating: NSAttributedString(), count: columnCount), count: rowCount)
            for cell in tableCells {
                let existing = NSMutableAttributedString(attributedString: rows[cell.row][cell.column])
                if existing.length > 0 { existing.append(NSAttributedString(string: "\n")) }
                existing.append(cell.content)
                rows[cell.row][cell.column] = existing
            }
            result.append(.table(rows: rows))
            tableCells = []
            currentTable = nil
        }

        var location = 0
        while location < string.length {
            let range = string.paragraphRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(range)
            var content = range
            // Paragraf sonu karakterleri içeriğe dahil değildir.
            while content.length > 0, let scalar = Unicode.Scalar(string.character(at: NSMaxRange(content) - 1)),
                  CharacterSet.newlines.contains(scalar) {
                content.length -= 1
            }
            let style = text.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
            if let block = style?.textBlocks.last as? NSTextTableBlock {
                if currentTable !== block.table { flushTable(); currentTable = block.table }
                tableCells.append((block.table, block.startingRow, block.startingColumn,
                                   text.attributedSubstring(from: content)))
                continue
            }
            flushTable()
            var runs: [Run] = []
            text.enumerateAttributes(in: content) { attributes, runRange, _ in
                runs.append(Run(text: string.substring(with: runRange), attributes: attributes))
            }
            result.append(.paragraph(runs: runs, style: style, list: style?.textLists.last))
        }
        flushTable()
        return result
    }

    /// Belgedeki en yaygın yazı boyutu (başlık tespiti için temel).
    static func bodySize(of text: NSAttributedString) -> CGFloat {
        var counts: [CGFloat: Int] = [:]
        text.enumerateAttribute(.font, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if let font = value as? NSFont { counts[font.pointSize.rounded(), default: 0] += range.length }
        }
        return counts.max { $0.value < $1.value }?.key ?? 12
    }

    /// Paragraf başlık mı? Kalın ve gövdeden belirgin büyük yazılar başlık sayılır.
    static func headingLevel(_ runs: [Run], body: CGFloat) -> Int? {
        let visible = runs.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !visible.isEmpty, visible.map(\.text).joined().count <= 200,
              let size = visible.compactMap(\.size).max() else { return nil }
        let ratio = size / max(body, 1)
        let bold = visible.allSatisfy(\.bold)
        if ratio >= 1.7 { return 1 }
        if ratio >= 1.35 { return 2 }
        if ratio >= 1.12 && bold { return 3 }
        return nil
    }

    static func imageData(of attachment: NSTextAttachment) -> (data: Data, name: String, size: CGSize)? {
        let wrapper = attachment.fileWrapper
        let name = wrapper?.preferredFilename ?? wrapper?.filename ?? "image.png"
        var data = wrapper?.regularFileContents ?? attachment.contents
        if data == nil, let image = attachment.image, let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff) {
            data = rep.representation(using: .png, properties: [:])
        }
        guard let data, NSImage(data: data) != nil else { return nil }
        var size = attachment.bounds.size
        if size == .zero, let image = NSImage(data: data) { size = image.size }
        return (data, name, size)
    }

    // MARK: HTML yazma

    /// Biçimli metni bağımsız bir XHTML sayfasına çevirir (EPUB ve PDF için).
    /// - Parameter image: Görsel verisini sayfada kullanılacak adrese çevirir (dosya adı ya da data: adresi).
    public static func xhtml(_ text: NSAttributedString, title: String,
                             image: (Data, String) -> String? = { data, name in RichText.dataURI(data, name: name) }) -> String {
        let body = bodySize(of: text)
        var html = ""
        var openList: (ordered: Bool, depth: Int)?

        func closeList() {
            if let list = openList { html += list.ordered ? "</ol>\n" : "</ul>\n"; openList = nil }
        }
        func runsHTML(_ runs: [Run]) -> String {
            runs.map { run -> String in
                if let picture = run.image {
                    guard let source = image(picture.data, picture.name) else { return "" }
                    let width = picture.size.width > 0 ? #" style="width:\#(Int(picture.size.width))pt;max-width:100%""# : ""
                    return #"<img src="\#(escape(source))" alt=""\#(width)/>"#
                }
                var piece = escape(run.text.replacingOccurrences(of: "\u{FFFC}", with: ""))
                    .replacingOccurrences(of: "\u{2028}", with: "<br/>")
                if piece.isEmpty { return "" }
                var css: [String] = []
                if let size = run.size, abs(size - body) >= 1 { css.append("font-size:\(Int(size.rounded()))pt") }
                if let color = run.color { css.append("color:\(color)") }
                if !css.isEmpty { piece = #"<span style="\#(css.joined(separator: ";"))">\#(piece)</span>"# }
                if run.bold { piece = "<strong>\(piece)</strong>" }
                if run.italic { piece = "<em>\(piece)</em>" }
                if run.underline { piece = "<u>\(piece)</u>" }
                if run.strike { piece = "<s>\(piece)</s>" }
                if let link = run.link, !link.lowercased().hasPrefix("javascript:") {
                    piece = #"<a href="\#(escape(link))">\#(piece)</a>"#
                }
                return piece
            }.joined()
        }

        for block in blocks(of: text) {
            switch block {
            case .table(let rows):
                closeList()
                html += "<table>\n"
                for row in rows {
                    html += "<tr>" + row.map { cell in
                        "<td>" + runsHTML(blocks(of: cell).flatMap { block -> [Run] in
                            if case .paragraph(let runs, _, _) = block { return runs + [Run(text: "\u{2028}", attributes: [:])] }
                            return []
                        }.dropLast()) + "</td>"
                    }.joined() + "</tr>\n"
                }
                html += "</table>\n"
            case .paragraph(let runs, let style, let list):
                let inner = runsHTML(runs)
                if let list {
                    let ordered = list.markerFormat.rawValue.contains("decimal") || list.markerFormat.rawValue.contains("alpha")
                        || list.markerFormat.rawValue.contains("roman")
                    if openList == nil || openList?.ordered != ordered {
                        closeList(); html += ordered ? "<ol>\n" : "<ul>\n"; openList = (ordered, 1)
                    }
                    // AppKit, liste işaretini metnin başına "\t•\t" biçiminde koyar.
                    let cleaned = inner.replacingOccurrences(of: #"^\t?[^\t]{0,8}\t"#, with: "", options: .regularExpression)
                    html += "<li>\(cleaned)</li>\n"
                    continue
                }
                closeList()
                if inner.isEmpty { html += "<p>&#160;</p>\n"; continue }
                var attributes = ""
                switch style?.alignment {
                case .center: attributes = #" style="text-align:center""#
                case .right: attributes = #" style="text-align:right""#
                case .justified: attributes = #" style="text-align:justify""#
                default: break
                }
                if let level = headingLevel(runs, body: body) {
                    html += "<h\(level)\(attributes)>\(inner)</h\(level)>\n"
                } else {
                    html += "<p\(attributes)>\(inner)</p>\n"
                }
            }
        }
        closeList()
        return page(title: title, body: html)
    }

    /// Ortak sayfa iskeleti ve sade, okunur biçem.
    static func page(title: String, body: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" lang="tr">
        <head>
        <meta charset="UTF-8"/>
        <title>\(escape(title))</title>
        <style>
        body { font-family: "Helvetica Neue", Helvetica, Arial, sans-serif; font-size: 12pt; line-height: 1.45; color: #111; }
        h1 { font-size: 1.8em; } h2 { font-size: 1.4em; } h3 { font-size: 1.15em; }
        p { margin: 0 0 0.6em 0; }
        table { border-collapse: collapse; margin: 0.6em 0; }
        td { border: 1px solid #999; padding: 3pt 6pt; vertical-align: top; }
        img { max-width: 100%; height: auto; }
        </style>
        </head>
        <body>
        \(body)</body>
        </html>
        """
    }

    public static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    public static func dataURI(_ data: Data, name: String) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        let type = ["jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "tif": "image/tiff",
                    "tiff": "image/tiff", "webp": "image/webp", "heic": "image/heic"][ext] ?? "image/png"
        return "data:\(type);base64,\(data.base64EncodedString())"
    }

    // MARK: Markdown ve düz metin

    /// Biçimli metni Markdown'a çevirir. Görseller Markdown'da taşınamadığından yer tutucuyla gösterilir.
    public static func markdown(_ text: NSAttributedString) -> String {
        let body = bodySize(of: text)
        var lines: [String] = []
        func inline(_ runs: [Run]) -> String {
            runs.map { run -> String in
                if run.image != nil { return "[görsel]" }
                var piece = run.text.replacingOccurrences(of: "\u{FFFC}", with: "")
                    .replacingOccurrences(of: #"([\\`*_\[\]#])"#, with: #"\\$1"#, options: .regularExpression)
                    .replacingOccurrences(of: "\u{2028}", with: "  \n")
                let trimmed = piece.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty else { return piece }
                // İşaretler boşluk dışına yazılır: "** kalın**" Markdown'da geçersizdir.
                let lead = String(piece.prefix(while: { $0 == " " }))
                let trail = String(piece.reversed().prefix(while: { $0 == " " }))
                piece = trimmed
                if run.bold && run.italic { piece = "***\(piece)***" }
                else if run.bold { piece = "**\(piece)**" }
                else if run.italic { piece = "*\(piece)*" }
                if run.strike { piece = "~~\(piece)~~" }
                if let link = run.link { piece = "[\(piece)](\(link))" }
                return lead + piece + trail
            }.joined()
        }
        for block in blocks(of: text) {
            switch block {
            case .table(let rows):
                guard let first = rows.first else { continue }
                let cell = { (value: NSAttributedString) in
                    value.string.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ")
                }
                lines.append("| " + first.map(cell).joined(separator: " | ") + " |")
                lines.append("|" + Array(repeating: " --- |", count: first.count).joined())
                for row in rows.dropFirst() { lines.append("| " + row.map(cell).joined(separator: " | ") + " |") }
                lines.append("")
            case .paragraph(let runs, _, let list):
                let content = inline(runs)
                if let list {
                    let ordered = list.markerFormat.rawValue.contains("decimal")
                    let cleaned = content.replacingOccurrences(of: #"^\t?[^\t]{0,8}\t"#, with: "", options: .regularExpression)
                    lines.append((ordered ? "1. " : "- ") + cleaned)
                    continue
                }
                if lines.last?.hasPrefix("- ") == true || lines.last?.hasPrefix("1. ") == true { lines.append("") }
                if content.trimmingCharacters(in: .whitespaces).isEmpty { if lines.last != "" { lines.append("") }; continue }
                if let level = headingLevel(runs, body: body) {
                    let plain = runs.map(\.text).joined().trimmingCharacters(in: .whitespaces)
                    lines.append(String(repeating: "#", count: level) + " " + plain)
                } else {
                    lines.append(content)
                }
                lines.append("")
            }
        }
        while lines.last == "" { lines.removeLast() }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Görsel işaretleri ve tablo ayraçları temizlenmiş düz metin.
    public static func plainText(_ text: NSAttributedString) -> String {
        var lines: [String] = []
        for block in blocks(of: text) {
            switch block {
            case .table(let rows):
                for row in rows { lines.append(row.map { $0.string.replacingOccurrences(of: "\n", with: " ") }.joined(separator: "\t")) }
            case .paragraph(let runs, _, _):
                lines.append(runs.map(\.text).joined().replacingOccurrences(of: "\u{FFFC}", with: "")
                    .replacingOccurrences(of: "\u{2028}", with: "\n"))
            }
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .newlines) + "\n"
    }
}
