import AppKit
import ConversionKit
import Foundation
import JavaScriptCore
import Security

/// Apple Pages (.pages) belgelerini Pages uygulaması olmadan okur ve yazar.
/// Dosya biçimi işini cupertino-files (MIT) kütüphanesi yapar; `PagesBridge.js`
/// kütüphaneyi bizim ara modelimize bağlar. Her şey JavaScriptCore içinde, yerelde çalışır.
public enum PagesFile {
    /// Pages belgesini biçimli metne çevirir.
    public static func read(_ url: URL, cancel: CancellationFlag = CancellationFlag()) throws -> NSAttributedString {
        let package = try packageData(url)
        let json = try call("read", package.base64EncodedString(), cancel: cancel,
                            failure: "\(url.lastPathComponent) okunamadı")
        guard let model = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
            throw ConversionError.badInput("\(url.lastPathComponent) okunamadı.")
        }
        return attributed(from: model)
    }

    /// Biçimli metinden yeni bir Pages belgesi verisi üretir.
    public static func data(from text: NSAttributedString, cancel: CancellationFlag = CancellationFlag()) throws -> Data {
        let json = try JSONSerialization.data(withJSONObject: model(from: text))
        let base64 = try call("write", String(decoding: json, as: UTF8.self), cancel: cancel,
                              failure: "Pages belgesi oluşturulamadı")
        guard let data = Data(base64Encoded: base64), !data.isEmpty else {
            throw ConversionError.failed("Pages belgesi oluşturulamadı.")
        }
        return data
    }

    /// Pages belgesi bir klasör paketi (eski kayıtlar) ya da tek ZIP dosyası olabilir.
    static func packageData(_ url: URL) throws -> Data {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else {
            throw ConversionError.badInput("\(url.lastPathComponent) bulunamadı.")
        }
        guard isFolder.boolValue else { return try Data(contentsOf: url) }
        let scratch = try OutputNaming.scratchFolder()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let zip = scratch.appendingPathComponent("package.zip")
        try ToolProcess.run(URL(fileURLWithPath: "/usr/bin/ditto"), ["-c", "-k", "--norsrc", url.path, zip.path])
        return try Data(contentsOf: zip)
    }

    // MARK: JavaScriptCore

    static func scriptURLs() throws -> [URL] {
        // Önce köprü (tarayıcı işlevlerini kurar), sonra kütüphane.
        let names = ["PagesBridge.js", "cupertino-files.js"]
        if let resources = Bundle.main.resourceURL,
           names.allSatisfy({ FileManager.default.fileExists(atPath: resources.appendingPathComponent($0).path) }) {
            return names.map { resources.appendingPathComponent($0) }
        }
        // Geliştirme sırasında (swift test / swift run) depodaki dosyalar kullanılır.
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let candidates = [repo.appendingPathComponent("Resources/Pages/PagesBridge.js"),
                          repo.appendingPathComponent("Resources/ThirdParty/cupertino-files/cupertino-files.js")]
        guard candidates.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else {
            throw ConversionError.toolMissing("Pages kitaplığı (uygulama paketi eksik)")
        }
        return candidates
    }

    static func call(_ function: String, _ argument: String, cancel: CancellationFlag, failure: String) throws -> String {
        try cancel.throwIfCancelled()
        guard let context = JSContext() else { throw ConversionError.failed("\(failure): JavaScript ortamı başlatılamadı.") }
        var exception: String?
        context.exceptionHandler = { _, value in exception = value?.toString() ?? "bilinmeyen hata" }

        let host = JSValue(newObjectIn: context)
        let random: @convention(block) (Int) -> String = { count in
            guard (0...65_536).contains(count) else { return "" }
            var bytes = [UInt8](repeating: 0, count: count)
            _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
            return Data(bytes).base64EncodedString()
        }
        let cancelled: @convention(block) () -> Bool = { cancel.isRaised }
        host?.setObject(random, forKeyedSubscript: "random" as NSString)
        host?.setObject(cancelled, forKeyedSubscript: "cancelled" as NSString)
        context.setObject(host, forKeyedSubscript: "MSHost" as NSString)

        for script in try scriptURLs() {
            context.evaluateScript(try String(contentsOf: script, encoding: .utf8), withSourceURL: script)
            if let exception { throw ConversionError.failed("\(failure): Pages kitaplığı yüklenemedi (\(exception)).") }
        }
        let result = context.objectForKeyedSubscript("PagesBridge")?.objectForKeyedSubscript(function)?
            .call(withArguments: [argument])
        try cancel.throwIfCancelled()
        if let exception { throw ConversionError.badInput("\(failure): \(exception)") }
        guard let text = result?.toString(), result?.isString == true else {
            throw ConversionError.failed("\(failure).")
        }
        return text
    }

    // MARK: Ara model ↔ biçimli metin

    static func model(from text: NSAttributedString) -> [String: Any] {
        var blocks: [[String: Any]] = []
        for block in RichText.blocks(of: text) {
            switch block {
            case .table(let rows):
                blocks.append(["kind": "table", "rows": rows.map { $0.map { $0.string } }, "headerRows": 0])
            case .paragraph(let runs, let style, _):
                var paragraph: [String: Any] = ["kind": "paragraph"]
                switch style?.alignment {
                case .center: paragraph["align"] = "center"
                case .right: paragraph["align"] = "right"
                case .justified: paragraph["align"] = "justify"
                default: break
                }
                if let style, style.paragraphSpacingBefore > 0 { paragraph["spaceBefore"] = style.paragraphSpacingBefore }
                if let style, style.paragraphSpacing > 0 { paragraph["spaceAfter"] = style.paragraphSpacing }
                paragraph["runs"] = runs.compactMap { run -> [String: Any]? in
                    if let image = run.image {
                        var value: [String: Any] = ["image": image.data.base64EncodedString(), "name": image.name]
                        if image.size.width > 0 { value["width"] = image.size.width; value["height"] = image.size.height }
                        return value
                    }
                    let text = run.text.replacingOccurrences(of: "\u{FFFC}", with: "")
                    guard !text.isEmpty else { return nil }
                    var value: [String: Any] = ["text": text]
                    if run.bold { value["bold"] = true }
                    if run.italic { value["italic"] = true }
                    if run.underline { value["underline"] = true }
                    if run.strike { value["strike"] = true }
                    if let size = run.size { value["size"] = size }
                    if let font = (run.attributes[.font] as? NSFont)?.fontName, !font.hasPrefix(".") { value["font"] = font }
                    if let color = run.color { value["color"] = color }
                    if let link = run.link { value["link"] = link }
                    return value
                }
                blocks.append(paragraph)
            }
        }
        return ["blocks": blocks]
    }

    static func attributed(from model: [String: Any]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let base = NSFont(name: "Helvetica", size: 12) ?? .systemFont(ofSize: 12)
        func paragraphStyle(_ block: [String: Any]) -> NSParagraphStyle {
            let style = NSMutableParagraphStyle()
            switch block["align"] as? String {
            case "center": style.alignment = .center
            case "right": style.alignment = .right
            case "justify": style.alignment = .justified
            default: style.alignment = .natural
            }
            style.paragraphSpacingBefore = block["spaceBefore"] as? CGFloat ?? 0
            style.paragraphSpacing = block["spaceAfter"] as? CGFloat ?? 0
            return style
        }
        func font(_ run: [String: Any]) -> NSFont {
            let size = run["size"] as? CGFloat ?? 12
            var font = (run["font"] as? String).flatMap { NSFont(name: $0, size: size) } ?? base.withSize(size)
            let manager = NSFontManager.shared
            if run["bold"] as? Bool == true { font = manager.convert(font, toHaveTrait: .boldFontMask) }
            if run["italic"] as? Bool == true { font = manager.convert(font, toHaveTrait: .italicFontMask) }
            return font
        }
        if let header = model["header"] as? String, !header.isEmpty {
            result.append(NSAttributedString(string: header + "\n", attributes: [.font: base.withSize(10), .foregroundColor: NSColor.gray]))
        }
        for block in model["blocks"] as? [[String: Any]] ?? [] {
            if block["kind"] as? String == "table" {
                let rows = block["rows"] as? [[String]] ?? []
                let columns = rows.map(\.count).max() ?? 0
                guard columns > 0 else { continue }
                let table = NSTextTable()
                table.numberOfColumns = columns
                table.collapsesBorders = true
                for (r, row) in rows.enumerated() {
                    for c in 0..<columns {
                        let cell = NSTextTableBlock(table: table, startingRow: r, rowSpan: 1, startingColumn: c, columnSpan: 1)
                        cell.setWidth(0.5, type: .absoluteValueType, for: .border)
                        cell.setBorderColor(.gray)
                        cell.setWidth(4, type: .absoluteValueType, for: .padding)
                        let style = NSMutableParagraphStyle()
                        style.textBlocks = [cell]
                        let value = c < row.count ? row[c] : ""
                        result.append(NSAttributedString(string: value + "\n", attributes: [.font: base, .paragraphStyle: style]))
                    }
                }
                continue
            }
            let style = paragraphStyle(block)
            let paragraph = NSMutableAttributedString()
            for run in block["runs"] as? [[String: Any]] ?? [] {
                if let encoded = run["image"] as? String, let data = Data(base64Encoded: encoded) {
                    let wrapper = FileWrapper(regularFileWithContents: data)
                    wrapper.preferredFilename = run["name"] as? String ?? "image.png"
                    let attachment = NSTextAttachment(fileWrapper: wrapper)
                    if let width = run["width"] as? CGFloat, let height = run["height"] as? CGFloat, width > 0, height > 0 {
                        attachment.bounds = CGRect(x: 0, y: 0, width: width, height: height)
                    }
                    paragraph.append(NSAttributedString(attachment: attachment))
                    continue
                }
                var attributes: [NSAttributedString.Key: Any] = [.font: font(run)]
                if run["underline"] as? Bool == true { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
                if run["strike"] as? Bool == true { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                if let hex = run["color"] as? String, let color = NSColor(hex: hex) { attributes[.foregroundColor] = color }
                if let link = run["link"] as? String, let url = URL(string: link) { attributes[.link] = url }
                paragraph.append(NSAttributedString(string: run["text"] as? String ?? "", attributes: attributes))
            }
            paragraph.append(NSAttributedString(string: "\n", attributes: [.font: base]))
            paragraph.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: paragraph.length))
            result.append(paragraph)
        }
        if let footer = model["footer"] as? String, !footer.isEmpty {
            result.append(NSAttributedString(string: footer + "\n", attributes: [.font: base.withSize(10), .foregroundColor: NSColor.gray]))
        }
        return result
    }
}

extension NSColor {
    /// "#rrggbb" biçimindeki rengi sRGB olarak okur.
    convenience init?(hex: String) {
        let digits = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard digits.count == 6, let value = Int(digits, radix: 16) else { return nil }
        self.init(srgbRed: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255,
                  blue: CGFloat(value & 255) / 255, alpha: 1)
    }
}
