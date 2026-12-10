import Foundation

/// Küçük, bağımlılıksız Markdown → HTML dönüştürücü (CommonMark'ın yaygın kısmı + GFM tablo,
/// üstü çizili, görev listesi, çıplak bağlantı). Ham HTML desteklenmez; tüm metin kaçışlanır.
public enum MarkdownHTML {

    /// Yalnızca gövde HTML'i. `image` görsel adreslerini değiştirmek için (ör. yerel dosyayı gömmek).
    public static func body(_ markdown: String, image: ((String) -> String?)? = nil) -> String {
        var renderer = Renderer(image: image)
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\t", with: "    ").components(separatedBy: "\n")
        return renderer.blocks(lines)
    }

    /// Tam, bağımsız HTML belgesi (açık/koyu tema stiliyle).
    public static func document(_ markdown: String, title: String, image: ((String) -> String?)? = nil, forPrint: Bool = false) -> String {
        """
        <!DOCTYPE html>
        <html lang="tr"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(escape(title))</title>
        <style>\(forPrint ? printCSS : css)</style>
        </head><body><article class="markdown-body">
        \(body(markdown, image: image))
        </article></body></html>
        """
    }

    /// Belgedeki görsel adresleri (sırayla, tekrarsız).
    public static func imageSources(_ markdown: String) -> [String] {
        var found: [String] = []
        _ = body(markdown) { src in
            if !found.contains(src) { found.append(src) }
            return nil
        }
        return found
    }

    public static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for ch in s {
            switch ch {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default: out.append(ch)
            }
        }
        return out
    }

    // MARK: - Blok düzeyi

    struct Renderer {
        let image: ((String) -> String?)?

        static func indent(_ line: String) -> Int { line.prefix { $0 == " " }.count }
        static func isBlank(_ line: String) -> Bool { line.allSatisfy { $0 == " " } }

        static func heading(_ line: String) -> (Int, String)? {
            let t = line.drop { $0 == " " }
            guard indent(line) < 4 else { return nil }
            let hashes = t.prefix { $0 == "#" }.count
            guard (1...6).contains(hashes) else { return nil }
            let rest = t.dropFirst(hashes)
            guard rest.isEmpty || rest.first == " " else { return nil }
            var text = rest.trimmingCharacters(in: .whitespaces)
            // Kapanış #'leri
            if let r = text.range(of: #"\s+#+$"#, options: .regularExpression) { text.removeSubrange(r) }
            else if text.allSatisfy({ $0 == "#" }) { text = "" }
            return (hashes, text)
        }

        static func isRule(_ line: String) -> Bool {
            guard indent(line) < 4 else { return false }
            let chars = line.filter { $0 != " " }
            guard chars.count >= 3, let first = chars.first, "-*_".contains(first) else { return false }
            return chars.allSatisfy { $0 == first }
        }

        static func fence(_ line: String) -> (marker: String, info: String)? {
            guard indent(line) < 4 else { return nil }
            let t = line.drop { $0 == " " }
            for c in ["`", "~"] {
                let n = t.prefix { String($0) == c }.count
                if n >= 3 {
                    let info = t.dropFirst(n).trimmingCharacters(in: .whitespaces)
                    if c == "`" && info.contains("`") { return nil }
                    return (String(repeating: c, count: n), info)
                }
            }
            return nil
        }

        struct ListMarker { let ordered: Bool; let start: Int; let content: Int; let bullet: Character; let text: String }

        static func listMarker(_ line: String) -> ListMarker? {
            let ind = indent(line)
            let t = Array(line.dropFirst(ind))
            guard let first = t.first else { return nil }
            if "-*+".contains(first) {
                guard t.count == 1 || t[1] == " " else { return nil }
                let spaces = t.dropFirst().prefix { $0 == " " }.count
                let pad = (1...4).contains(spaces) ? spaces : 1
                return ListMarker(ordered: false, start: 1, content: ind + 1 + pad, bullet: first,
                                  text: String(t.dropFirst(1 + min(spaces, pad))))
            }
            let digits = t.prefix { $0.isASCII && $0.isNumber }
            guard (1...9).contains(digits.count), t.count > digits.count, ".)".contains(t[digits.count]) else { return nil }
            let after = t.dropFirst(digits.count + 1)
            guard after.isEmpty || after.first == " " else { return nil }
            let spaces = after.prefix { $0 == " " }.count
            let pad = (1...4).contains(spaces) ? spaces : 1
            return ListMarker(ordered: true, start: Int(String(digits)) ?? 1, content: ind + digits.count + 1 + pad,
                              bullet: t[digits.count], text: String(after.dropFirst(min(spaces, pad))))
        }

        static func tableCells(_ line: String) -> [String] {
            var t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("|") { t.removeFirst() }
            if t.hasSuffix("|") && !t.hasSuffix("\\|") { t.removeLast() }
            var cells: [String] = [], current = "", escaped = false, inCode = false
            for ch in t {
                if escaped { current.append(ch == "|" ? "|" : "\\"); if ch != "|" { current.append(ch) }; escaped = false; continue }
                if ch == "\\" { escaped = true; continue }
                if ch == "`" { inCode.toggle() }
                if ch == "|" && !inCode { cells.append(current.trimmingCharacters(in: .whitespaces)); current = ""; continue }
                current.append(ch)
            }
            if escaped { current.append("\\") }
            cells.append(current.trimmingCharacters(in: .whitespaces))
            return cells
        }

        static func tableAlignments(_ line: String) -> [String?]? {
            guard line.contains("-"), line.contains("|") || line.contains(":") else { return nil }
            let cells = tableCells(line)
            var result: [String?] = []
            for cell in cells {
                guard cell.range(of: #"^:?-+:?$"#, options: .regularExpression) != nil else { return nil }
                let l = cell.hasPrefix(":"), r = cell.hasSuffix(":")
                result.append(l && r ? "center" : r ? "right" : l ? "left" : nil)
            }
            return result
        }

        /// Paragrafı bölen (yeni blok başlatan) satır mı?
        static func interrupts(_ line: String) -> Bool {
            heading(line) != nil || isRule(line) || fence(line) != nil
                || line.drop(while: { $0 == " " }).hasPrefix(">")
                || (listMarker(line).map { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty && (!$0.ordered || $0.start == 1) } ?? false)
        }

        mutating func blocks(_ lines: [String]) -> String {
            var html: [String] = []
            var i = 0
            while i < lines.count {
                let line = lines[i]
                if Self.isBlank(line) { i += 1; continue }

                // Kod bloğu (çitli)
                if let f = Self.fence(line) {
                    let ind = Self.indent(line)
                    var code: [String] = []
                    i += 1
                    while i < lines.count {
                        let l = lines[i]
                        let t = l.drop { $0 == " " }
                        if Self.indent(l) < 4, t.hasPrefix(f.marker), t.allSatisfy({ String($0) == String(f.marker.first!) || $0 == " " }) { i += 1; break }
                        var stripped = Substring(l)
                        var k = 0
                        while k < ind, stripped.first == " " { stripped = stripped.dropFirst(); k += 1 }
                        code.append(String(stripped))
                        i += 1
                    }
                    let lang = f.info.split(separator: " ").first.map { " class=\"language-\(MarkdownHTML.escape(String($0)))\"" } ?? ""
                    html.append("<pre><code\(lang)>\(MarkdownHTML.escape(code.joined(separator: "\n")))\(code.isEmpty ? "" : "\n")</code></pre>")
                    continue
                }

                // Girintili kod bloğu
                if Self.indent(line) >= 4 {
                    var code: [String] = []
                    while i < lines.count, Self.indent(lines[i]) >= 4 || Self.isBlank(lines[i]) {
                        code.append(String(lines[i].dropFirst(min(4, Self.indent(lines[i])))))
                        i += 1
                    }
                    while code.last.map(Self.isBlank) == true { code.removeLast() }
                    html.append("<pre><code>\(MarkdownHTML.escape(code.joined(separator: "\n")))\n</code></pre>")
                    continue
                }

                if let (level, text) = Self.heading(line) {
                    html.append("<h\(level) id=\"\(Self.slug(text))\">\(inline(text))</h\(level)>")
                    i += 1; continue
                }

                if Self.isRule(line) { html.append("<hr>"); i += 1; continue }

                // Alıntı
                if line.drop(while: { $0 == " " }).hasPrefix(">") {
                    var inner: [String] = []
                    while i < lines.count {
                        let t = lines[i].drop { $0 == " " }
                        if t.hasPrefix(">") {
                            var rest = t.dropFirst()
                            if rest.first == " " { rest = rest.dropFirst() }
                            inner.append(String(rest))
                        } else if !Self.isBlank(lines[i]), let last = inner.last, !Self.isBlank(last), !Self.interrupts(lines[i]) {
                            inner.append(lines[i]) // tembel devam satırı
                        } else { break }
                        i += 1
                    }
                    html.append("<blockquote>\n\(blocks(inner))\n</blockquote>")
                    continue
                }

                // Liste
                if let first = Self.listMarker(line) {
                    let (rendered, next) = list(lines, from: i, first: first)
                    html.append(rendered)
                    i = next
                    continue
                }

                // Tablo
                if i + 1 < lines.count, line.contains("|"), let aligns = Self.tableAlignments(lines[i + 1]) {
                    let header = Self.tableCells(line)
                    if header.count == aligns.count {
                        var rows: [[String]] = []
                        i += 2
                        while i < lines.count, !Self.isBlank(lines[i]), lines[i].contains("|") {
                            rows.append(Self.tableCells(lines[i])); i += 1
                        }
                        func cell(_ tag: String, _ text: String, _ col: Int) -> String {
                            let a = col < aligns.count ? aligns[col].map { " style=\"text-align:\($0)\"" } ?? "" : ""
                            return "<\(tag)\(a)>\(inline(text))</\(tag)>"
                        }
                        var t = "<table>\n<thead><tr>" + header.enumerated().map { cell("th", $1, $0) }.joined() + "</tr></thead>"
                        if !rows.isEmpty {
                            t += "\n<tbody>\n" + rows.map { row in
                                "<tr>" + (0..<header.count).map { cell("td", $0 < row.count ? row[$0] : "", $0) }.joined() + "</tr>"
                            }.joined(separator: "\n") + "\n</tbody>"
                        }
                        html.append(t + "\n</table>")
                        continue
                    }
                }

                // Paragraf (+ setext başlık)
                var para: [String] = [line]
                i += 1
                var setext: Int?
                while i < lines.count, !Self.isBlank(lines[i]) {
                    let l = lines[i]
                    let t = l.trimmingCharacters(in: .whitespaces)
                    if Self.indent(l) < 4, !t.isEmpty, t.allSatisfy({ $0 == "=" }) { setext = 1; i += 1; break }
                    if Self.indent(l) < 4, t.count >= 1, t.allSatisfy({ $0 == "-" }), para.count >= 1 { setext = 2; i += 1; break }
                    if Self.interrupts(l) { break }
                    if l.contains("|"), i + 1 < lines.count, Self.tableAlignments(lines[i + 1]) != nil { break }
                    para.append(l)
                    i += 1
                }
                if let level = setext {
                    let text = para.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
                    html.append("<h\(level) id=\"\(Self.slug(text))\">\(inline(text))</h\(level)>")
                } else {
                    html.append("<p>\(paragraph(para))</p>")
                }
            }
            return html.joined(separator: "\n")
        }

        /// Satırları birleştirir; iki boşluk veya ters bölü ile biten satır <br> olur.
        mutating func paragraph(_ lines: [String]) -> String {
            var parts: [String] = []
            for (n, raw) in lines.enumerated() {
                var line = String(raw.drop { $0 == " " })
                let last = n == lines.count - 1
                var hard = false
                if !last {
                    if line.hasSuffix("  ") { hard = true }
                    else if line.hasSuffix("\\") { hard = true; line.removeLast() }
                }
                line = String(line.reversed().drop { $0 == " " }.reversed())
                parts.append(inline(line) + (hard ? "<br>" : ""))
            }
            return parts.joined(separator: "\n")
        }

        mutating func list(_ lines: [String], from start: Int, first: ListMarker) -> (String, Int) {
            var items: [[String]] = []
            var i = start
            var loose = false
            var marker = first
            var sawBlankBetween = false
            while i < lines.count {
                // Bir öğe: işaret satırı + girintili / tembel devam satırları.
                var item: [String] = [marker.text]
                let contentIndent = marker.text.trimmingCharacters(in: .whitespaces).isEmpty ? Self.indent(lines[i]) + 2 : marker.content
                i += 1
                var pendingBlank = false
                while i < lines.count {
                    let l = lines[i]
                    if Self.isBlank(l) { pendingBlank = true; item.append(""); i += 1; continue }
                    if Self.indent(l) >= contentIndent {
                        item.append(String(l.dropFirst(contentIndent)))
                        pendingBlank = false; i += 1; continue
                    }
                    if !pendingBlank, Self.listMarker(l) == nil, !Self.interrupts(l), let last = item.last, !Self.isBlank(last) {
                        item.append(l.trimmingCharacters(in: .whitespaces)); i += 1; continue // tembel devam
                    }
                    break
                }
                // Sondaki boş satırlar öğeye ait değil.
                var trailing = 0
                while item.count > 1, item.last == "" { item.removeLast(); trailing += 1 }
                if trailing > 0 { sawBlankBetween = true }
                // Öğe içindeki boş satır (alt liste dışında) gevşek liste demektir.
                for (n, l) in item.enumerated() where l.isEmpty && n + 1 < item.count && !item[n + 1].isEmpty {
                    if Self.listMarker(item[n + 1]) == nil && Self.indent(item[n + 1]) == 0 { loose = true }
                }
                items.append(item)
                // Aynı türden sonraki öğe?
                guard i < lines.count, let next = Self.listMarker(lines[i]),
                      next.ordered == first.ordered, next.bullet == first.bullet,
                      Self.indent(lines[i]) < contentIndent else { break }
                if sawBlankBetween { loose = true }
                sawBlankBetween = false
                marker = next
            }

            let tag = first.ordered ? "ol" : "ul"
            let startAttr = first.ordered && first.start != 1 ? " start=\"\(first.start)\"" : ""
            var out = "<\(tag)\(startAttr)>\n"
            for item in items {
                var lines = item
                var checkbox = ""
                if !first.ordered, let head = lines.first {
                    let t = head.prefix(4)
                    if t.hasPrefix("[ ] ") || head == "[ ]" { checkbox = "<input type=\"checkbox\" disabled> "; lines[0] = String(head.dropFirst(min(4, head.count))) }
                    else if t.lowercased().hasPrefix("[x] ") || head.lowercased() == "[x]" { checkbox = "<input type=\"checkbox\" checked disabled> "; lines[0] = String(head.dropFirst(min(4, head.count))) }
                }
                var inner = blocks(lines)
                if !loose {
                    // Sıkı liste: paragrafları açmadan yaz.
                    inner = inner.replacingOccurrences(of: #"<p>([\s\S]*?)</p>"#, with: "$1", options: .regularExpression)
                }
                let cls = checkbox.isEmpty ? "" : " class=\"task\""
                out += "<li\(cls)>\(checkbox)\(inner)</li>\n"
            }
            return (out + "</\(tag)>", i)
        }

        static func slug(_ text: String) -> String {
            let lowered = text.lowercased(with: Locale(identifier: "tr_TR"))
            var s = ""
            for ch in lowered {
                if ch.isLetter || ch.isNumber { s.append(ch) }
                else if ch == " " || ch == "-" { if !s.hasSuffix("-") { s.append("-") } }
            }
            return MarkdownHTML.escape(s.trimmingCharacters(in: CharacterSet(charactersIn: "-")))
        }

        // MARK: - Satır içi

        mutating func inline(_ text: String) -> String {
            Inline(chars: Array(text), image: image).render()
        }
    }

    struct Inline {
        let chars: [Character]
        let image: ((String) -> String?)?

        static let punctuation = Set("!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~")

        func render() -> String { render(0, chars.count) }

        func render(_ from: Int, _ to: Int) -> String {
            var out = ""
            var i = from
            while i < to {
                let c = chars[i]
                // Ters bölü kaçışı
                if c == "\\", i + 1 < to, Self.punctuation.contains(chars[i + 1]) {
                    out += MarkdownHTML.escape(String(chars[i + 1])); i += 2; continue
                }
                // Kod
                if c == "`" {
                    let run = count("`", at: i, to)
                    if let close = findRun("`", length: run, after: i + run, to) {
                        var code = String(chars[(i + run)..<close]).replacingOccurrences(of: "\n", with: " ")
                        if code.count >= 2, code.first == " ", code.last == " ", code.contains(where: { $0 != " " }) { code = String(code.dropFirst().dropLast()) }
                        out += "<code>\(MarkdownHTML.escape(code))</code>"
                        i = close + run; continue
                    }
                    out += String(repeating: "`", count: run); i += run; continue
                }
                // Görsel / bağlantı
                if c == "!" || c == "[", let (html, end) = link(at: i, to) { out += html; i = end; continue }
                // <https://…> otomatik bağlantı
                if c == "<", let close = chars[i..<to].firstIndex(of: ">") {
                    let inner = String(chars[(i + 1)..<close])
                    if inner.range(of: #"^(https?|mailto):[^\s<>]+$"#, options: .regularExpression) != nil {
                        out += "<a href=\"\(MarkdownHTML.escape(inner))\">\(MarkdownHTML.escape(inner))</a>"
                        i = close + 1; continue
                    }
                    if inner.range(of: #"^[^\s@<>]+@[^\s@<>]+\.[^\s@<>]+$"#, options: .regularExpression) != nil {
                        out += "<a href=\"mailto:\(MarkdownHTML.escape(inner))\">\(MarkdownHTML.escape(inner))</a>"
                        i = close + 1; continue
                    }
                }
                // Çıplak bağlantı (GFM)
                if c == "h", i == from || !(chars[i - 1].isLetter || chars[i - 1].isNumber), let (html, end) = bareURL(at: i, to) {
                    out += html; i = end; continue
                }
                // Vurgu
                if c == "*" || c == "_" || c == "~", let (html, end) = emphasis(at: i, to) { out += html; i = end; continue }
                out += MarkdownHTML.escape(String(c))
                i += 1
            }
            return out
        }

        func count(_ ch: Character, at i: Int, _ to: Int) -> Int {
            var n = 0
            while i + n < to, chars[i + n] == ch { n += 1 }
            return n
        }

        func findRun(_ ch: Character, length: Int, after start: Int, _ to: Int) -> Int? {
            var j = start
            while j < to {
                if chars[j] == ch {
                    let n = count(ch, at: j, to)
                    if n == length { return j }
                    j += n
                } else { j += 1 }
            }
            return nil
        }

        /// `[metin](adres "başlık")` veya `![alt](adres)`.
        func link(at i: Int, _ to: Int) -> (String, Int)? {
            let isImage = chars[i] == "!"
            let open = isImage ? i + 1 : i
            guard open < to, chars[open] == "[" else { return nil }
            // Eşleşen ] (iç içe köşeli parantez ve kod içini atla)
            var depth = 0, j = open, close: Int?
            while j < to {
                let c = chars[j]
                if c == "\\" { j += 2; continue }
                if c == "`" { let r = count("`", at: j, to); if let e = findRun("`", length: r, after: j + r, to) { j = e + r; continue }; j += r; continue }
                if c == "[" { depth += 1 }
                if c == "]" { depth -= 1; if depth == 0 { close = j; break } }
                j += 1
            }
            guard let close, close + 1 < to, chars[close + 1] == "(" else { return nil }
            // (adres "başlık") — adres içinde dengeli parantezler olabilir
            var k = close + 2
            while k < to, chars[k] == " " { k += 1 }
            var dest = "", parens = 0
            if k < to, chars[k] == "<" {
                k += 1
                while k < to, chars[k] != ">" { dest.append(chars[k]); k += 1 }
                guard k < to else { return nil }
                k += 1
            } else {
                while k < to {
                    let c = chars[k]
                    if c == " " { break }
                    if c == "\\", k + 1 < to { dest.append(chars[k + 1]); k += 2; continue }
                    if c == "(" { parens += 1 }
                    if c == ")" { if parens == 0 { break }; parens -= 1 }
                    dest.append(c); k += 1
                }
            }
            while k < to, chars[k] == " " { k += 1 }
            var title: String?
            if k < to, let q = Optional(chars[k]), q == "\"" || q == "'" {
                var t = "", m = k + 1
                while m < to, chars[m] != q { t.append(chars[m]); m += 1 }
                guard m < to else { return nil }
                title = t; k = m + 1
                while k < to, chars[k] == " " { k += 1 }
            }
            guard k < to, chars[k] == ")" else { return nil }
            let titleAttr = title.map { " title=\"\(MarkdownHTML.escape($0))\"" } ?? ""
            let end = k + 1
            if isImage {
                let alt = plain(open + 1, close)
                let src = image?(dest) ?? dest
                return ("<img src=\"\(MarkdownHTML.escape(Self.safe(src, image: true)))\" alt=\"\(MarkdownHTML.escape(alt))\"\(titleAttr)>", end)
            }
            return ("<a href=\"\(MarkdownHTML.escape(Self.safe(dest, image: false)))\"\(titleAttr)>\(render(open + 1, close))</a>", end)
        }

        /// javascript: gibi tehlikeli şemaları etkisizleştirir.
        static func safe(_ url: String, image: Bool) -> String {
            let lower = url.trimmingCharacters(in: .whitespaces).lowercased()
            if lower.hasPrefix("javascript:") || lower.hasPrefix("vbscript:") || (lower.hasPrefix("data:") && !(image && lower.hasPrefix("data:image/"))) { return "#" }
            return url
        }

        /// Görsel alt metni: biçimlendirme işaretleri olmadan.
        func plain(_ from: Int, _ to: Int) -> String {
            String(chars[from..<to]).replacingOccurrences(of: #"[*_`~\[\]]"#, with: "", options: .regularExpression)
        }

        func bareURL(at i: Int, _ to: Int) -> (String, Int)? {
            let rest = String(chars[i..<to])
            guard rest.hasPrefix("http://") || rest.hasPrefix("https://"),
                  let r = rest.range(of: #"^https?://[^\s<]+"#, options: .regularExpression) else { return nil }
            var url = String(rest[r])
            // Sondaki noktalama bağlantıya dahil değil; dengesiz kapanış parantezi de.
            while let last = url.last, ".,:;!?'\"*_~".contains(last) || (last == ")" && url.filter({ $0 == "(" }).count < url.filter({ $0 == ")" }).count) { url.removeLast() }
            guard url.count > 8 else { return nil }
            return ("<a href=\"\(MarkdownHTML.escape(url))\">\(MarkdownHTML.escape(url))</a>", i + url.count)
        }

        /// **kalın**, *italik*, ***ikisi***, ~~üstü çizili~~. Kapanış, boşlukla öncelenemez.
        func emphasis(at i: Int, _ to: Int) -> (String, Int)? {
            let c = chars[i]
            let run = count(c, at: i, to)
            if c == "~" {
                guard run == 2 else { return nil }
                guard i + 2 < to, chars[i + 2] != " ", let close = closing(c, length: 2, from: i + 2, to) else { return nil }
                return ("<del>\(render(i + 2, close))</del>", close + 2)
            }
            // "_" kelime içinde vurgu açmaz.
            if c == "_", i > 0, chars[i - 1].isLetter || chars[i - 1].isNumber { return nil }
            guard i + run < to, chars[i + run] != " " else { return nil }
            for length in [min(run, 3), 2, 1] where length <= run {
                guard let close = closing(c, length: length, from: i + length, to) else { continue }
                let inner = render(i + length, close)
                let html: String
                switch length {
                case 3: html = "<em><strong>\(inner)</strong></em>"
                case 2: html = "<strong>\(inner)</strong>"
                default: html = "<em>\(inner)</em>"
                }
                let prefix = String(repeating: c, count: run - length) // fazla işaretler düz metin
                return (MarkdownHTML.escape(prefix) + html, close + length)
            }
            return nil
        }

        /// Aynı uzunlukta, boşlukla öncelenmeyen kapanış koşusu. Kod ve bağlantıların içi atlanır.
        func closing(_ c: Character, length: Int, from start: Int, _ to: Int) -> Int? {
            var j = start
            while j < to {
                let ch = chars[j]
                if ch == "\\" { j += 2; continue }
                if ch == "`" { let r = count("`", at: j, to); if let e = findRun("`", length: r, after: j + r, to) { j = e + r; continue }; j += r; continue }
                if ch == "[", let (_, end) = link(at: j, to) { j = end; continue }
                if ch == c {
                    let n = count(c, at: j, to)
                    let afterOK = c != "_" || j + n >= to || !(chars[j + n].isLetter || chars[j + n].isNumber)
                    if n == length, j > start, chars[j - 1] != " ", afterOK { return j }
                    j += n; continue
                }
                j += 1
            }
            return nil
        }
    }

    // MARK: - Stil

    static let baseCSS = """
    :root { color-scheme: light dark; }
    body { margin: 0; font: 15px/1.6 -apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif; }
    .markdown-body { max-width: 820px; margin: 0 auto; padding: 28px 32px 48px; word-wrap: break-word; }
    h1, h2, h3, h4, h5, h6 { line-height: 1.25; margin: 1.4em 0 .6em; font-weight: 600; }
    h1 { font-size: 2em; padding-bottom: .3em; border-bottom: 1px solid var(--rule); }
    h2 { font-size: 1.5em; padding-bottom: .3em; border-bottom: 1px solid var(--rule); }
    h3 { font-size: 1.25em; } h4 { font-size: 1em; } h5 { font-size: .875em; } h6 { font-size: .85em; color: var(--muted); }
    .markdown-body > :first-child { margin-top: 0; }
    p, ul, ol, blockquote, pre, table { margin: 0 0 1em; }
    ul, ol { padding-left: 2em; } li + li { margin-top: .25em; } li > ul, li > ol { margin: .25em 0 0; }
    li.task { list-style: none; margin-left: -1.4em; } li.task input { margin: 0 .4em 0 0; vertical-align: middle; }
    a { color: var(--link); text-decoration: none; } a:hover { text-decoration: underline; }
    code { font: .88em ui-monospace, "SF Mono", Menlo, monospace; background: var(--code); padding: .15em .35em; border-radius: 4px; }
    pre { background: var(--code); padding: 14px 16px; border-radius: 6px; overflow: auto; line-height: 1.45; }
    pre code { background: none; padding: 0; font-size: .85em; }
    blockquote { margin-left: 0; padding: 0 1em; color: var(--muted); border-left: .25em solid var(--rule); }
    hr { height: 2px; border: 0; background: var(--rule); margin: 1.6em 0; }
    table { border-collapse: collapse; display: block; overflow: auto; }
    th, td { border: 1px solid var(--rule); padding: 6px 13px; } th { font-weight: 600; background: var(--code); }
    img { max-width: 100%; }
    del { color: var(--muted); }
    """

    static let css = baseCSS + """

    :root { --rule: #d8dee4; --muted: #59636e; --link: #0969da; --code: rgba(129,139,152,.14); }
    body { color: #1f2328; background: #ffffff; }
    @media (prefers-color-scheme: dark) {
      :root { --rule: #3d444d; --muted: #9198a1; --link: #4493f8; --code: rgba(101,108,118,.25); }
      body { color: #e6edf3; background: #1e1e1e; }
    }
    """

    /// PDF için her zaman açık tema; sayfa kenar boşlukları baskı ayarından gelir.
    static let printCSS = baseCSS + """

    :root { color-scheme: light; --rule: #d0d7de; --muted: #57606a; --link: #0969da; --code: #f3f4f6; }
    body { color: #1f2328; background: #ffffff; font-size: 11pt; }
    .markdown-body { max-width: none; padding: 0; }
    pre, table, img, blockquote { break-inside: avoid; }
    h1, h2, h3 { break-after: avoid; }
    """
}
