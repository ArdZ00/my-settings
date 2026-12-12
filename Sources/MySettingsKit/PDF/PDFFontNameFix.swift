import Foundation

/// PDFium, sayfa içeriğini yeniden yazarken yazı tiplerini alt küme önekini ("ABCDEF+") atılmış
/// BaseFont adına göre birleştirir. macOS'un ürettiği PDF'lerde aynı yazı tipinin farklı alt
/// kümeleri ("AAAAAB+Helvetica", "AAAAAC+Helvetica") bulunduğundan bu, düzenleme sonrası harflerin
/// bozulmasına yol açar. Bu tür, gömülü yazı tiplerine benzersiz BaseFont adı veren bir artımlı
/// güncelleme (incremental update) eklenir; yazı tipinin kendisi ve görünüm değişmez.
public enum PDFFontNameFix {
    struct ObjectText {
        let number: Int
        let generation: Int
        let text: String
    }

    /// Gerekirse düzeltilmiş veriyi, gerekmiyorsa (ya da güvenle yapılamıyorsa) aynı veriyi döndürür.
    public static func apply(_ data: Data) -> Data {
        guard let source = String(data: data, encoding: .isoLatin1) else { return data }
        let objects = collectObjects(source)
        guard !objects.isEmpty else { return data }

        // Yazı tipi sözlükleri, alt küme öneki atılmış ada göre gruplanır.
        var groups: [String: [ObjectText]] = [:]
        for object in objects.values.sorted(by: { $0.number < $1.number }) {
            let dict = object.text
            guard dict.range(of: #"/Type\s*/Font\b"#, options: .regularExpression) != nil,
                  let subtype = firstMatch(#"/Subtype\s*/(\w+)"#, in: dict),
                  ["Type1", "TrueType", "Type0", "MMType1"].contains(subtype),
                  let base = firstMatch(#"/BaseFont\s*/([^\s/\[\]<>()]+)"#, in: dict) else { continue }
            groups[strip(base), default: []].append(object)
        }
        var updated: [ObjectText] = []
        for (_, fonts) in groups where fonts.count > 1 {
            for font in fonts.dropFirst() where isEmbedded(font.text, objects: objects) {
                guard let range = font.text.range(of: #"/BaseFont\s*/[^\s/\[\]<>()]+"#, options: .regularExpression) else { continue }
                let original = String(font.text[range])
                let renamed = original + "-mf\(font.number)"
                updated.append(ObjectText(number: font.number, generation: font.generation,
                                          text: font.text.replacingCharacters(in: range, with: renamed)))
            }
        }
        guard !updated.isEmpty, let update = incrementalUpdate(source, objects: updated) else { return data }
        var result = data
        result.append(update.data(using: .isoLatin1)!)
        return result
    }

    /// Görüntüleme için: eklediğimiz "-mfN" sonekini ve alt küme önekini kaldırır.
    public static func displayName(_ name: String) -> String {
        var n = strip(name)
        if let r = n.range(of: #"-mf\d+$"#, options: .regularExpression) { n.removeSubrange(r) }
        return n
    }

    static func strip(_ name: String) -> String {
        let parts = name.split(separator: "+", maxSplits: 1)
        if parts.count == 2, parts[0].count == 6, parts[0].allSatisfy({ $0.isUppercase }) { return String(parts[1]) }
        return name
    }

    // MARK: Nesneleri bulma

    /// Düz nesneler ve nesne akışları (ObjStm) içindeki sözlükler; aynı numaranın son sürümü geçerli.
    static func collectObjects(_ s: String) -> [Int: ObjectText] {
        var result: [Int: ObjectText] = [:]
        let ns = s as NSString
        let header = try! NSRegularExpression(pattern: #"(?<![0-9])(\d+)\s+(\d+)\s+obj\b\s*"#)
        var objStreams: [String] = []
        header.enumerateMatches(in: s, range: NSRange(location: 0, length: ns.length)) { match, _, _ in
            guard let match else { return }
            let start = match.range.upperBound
            guard start < ns.length, ns.substring(with: NSRange(location: start, length: min(2, ns.length - start))) == "<<",
                  let end = dictionaryEnd(ns, from: start) else { return }
            let number = Int(ns.substring(with: match.range(at: 1))) ?? 0
            let generation = Int(ns.substring(with: match.range(at: 2))) ?? 0
            let dict = ns.substring(with: NSRange(location: start, length: end - start))
            if dict.range(of: #"/Type\s*/ObjStm\b"#, options: .regularExpression) != nil {
                if let stream = streamBody(ns, after: end) { objStreams.append(contentsOf: objectStream(dict: dict, body: stream, into: &result)) }
                return
            }
            // Akışlı nesnelerde yalnızca sözlük (yazı tipi sözlükleri zaten akış değildir).
            result[number] = ObjectText(number: number, generation: generation, text: dict)
        }
        return result
    }

    /// "<<" ile başlayan sözlüğün bittiği konum (iç içe sözlükler ve dizeler atlanır).
    static func dictionaryEnd(_ ns: NSString, from start: Int) -> Int? {
        var depth = 0, i = start, paren = 0
        let n = ns.length
        while i < n {
            let c = ns.character(at: i)
            if paren > 0 {
                if c == 0x5C { i += 2; continue }           // \
                if c == 0x28 { paren += 1 } else if c == 0x29 { paren -= 1 }
            } else if c == 0x28 { paren = 1 }
            else if c == 0x3C, i + 1 < n, ns.character(at: i + 1) == 0x3C { depth += 1; i += 2; continue }
            else if c == 0x3E, i + 1 < n, ns.character(at: i + 1) == 0x3E {
                depth -= 1; i += 2
                if depth == 0 { return i }
                continue
            }
            i += 1
            if i - start > 1_000_000 { return nil }
        }
        return nil
    }

    static func streamBody(_ ns: NSString, after end: Int) -> Data? {
        let rest = NSRange(location: end, length: min(64, ns.length - end))
        let head = ns.range(of: "stream", options: [], range: rest)
        guard head.location != NSNotFound else { return nil }
        var start = head.upperBound
        if start < ns.length, ns.character(at: start) == 0x0D { start += 1 }
        if start < ns.length, ns.character(at: start) == 0x0A { start += 1 }
        let tail = ns.range(of: "endstream", options: [], range: NSRange(location: start, length: ns.length - start))
        guard tail.location != NSNotFound else { return nil }
        return ns.substring(with: NSRange(location: start, length: tail.location - start)).data(using: .isoLatin1)
    }

    /// Flate ile sıkıştırılmış nesne akışından sözlükleri çıkarır.
    static func objectStream(dict: String, body: Data, into result: inout [Int: ObjectText]) -> [String] {
        guard dict.contains("/FlateDecode"), !dict.contains("/DecodeParms"),
              let n = firstMatch(#"/N\s+(\d+)"#, in: dict).flatMap(Int.init),
              let first = firstMatch(#"/First\s+(\d+)"#, in: dict).flatMap(Int.init),
              body.count > 2, let inflated = try? (body.dropFirst(2) as NSData).decompressed(using: .zlib) as Data,
              let text = String(data: inflated, encoding: .isoLatin1) else { return [] }
        let numbers = text.prefix(first).split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\r" }).compactMap { Int($0) }
        guard numbers.count >= n * 2 else { return [] }
        let chars = Array(text.utf16)
        for k in 0..<n {
            let number = numbers[2 * k], start = first + numbers[2 * k + 1]
            let end = k + 1 < n ? first + numbers[2 * k + 3] : chars.count
            guard start < end, end <= chars.count else { continue }
            let body = String(decoding: chars[start..<end], as: UTF16.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if body.hasPrefix("<<"), result[number] == nil {
                result[number] = ObjectText(number: number, generation: 0, text: body)
            }
        }
        return []
    }

    static func isEmbedded(_ dict: String, objects: [Int: ObjectText]) -> Bool {
        if dict.range(of: #"/Subtype\s*/Type0"#, options: .regularExpression) != nil { return true }
        guard let ref = firstMatch(#"/FontDescriptor\s+(\d+)\s+\d+\s+R"#, in: dict).flatMap(Int.init),
              let descriptor = objects[ref]?.text else { return false }
        return descriptor.range(of: #"/FontFile[23]?\b"#, options: .regularExpression) != nil
    }

    // MARK: Artımlı güncelleme

    static func incrementalUpdate(_ s: String, objects: [ObjectText]) -> String? {
        let ns = s as NSString
        // Son startxref ve deneme sözlüğü.
        let sx = ns.range(of: "startxref", options: .backwards)
        guard sx.location != NSNotFound,
              let prev = firstMatch(#"startxref\s+(\d+)"#, in: ns.substring(from: sx.location)).flatMap(Int.init),
              prev < ns.length else { return nil }
        let classic = ns.substring(with: NSRange(location: prev, length: min(4, ns.length - prev))) == "xref"
        let trailer: String
        if classic {
            let t = ns.range(of: "trailer", options: .backwards)
            guard t.location != NSNotFound,
                  let open = Optional(ns.range(of: "<<", options: [], range: NSRange(location: t.location, length: ns.length - t.location))),
                  open.location != NSNotFound, let end = dictionaryEnd(ns, from: open.location) else { return nil }
            trailer = ns.substring(with: NSRange(location: open.location, length: end - open.location))
        } else {
            let open = ns.range(of: "<<", options: [], range: NSRange(location: prev, length: min(200, ns.length - prev)))
            guard open.location != NSNotFound, let end = dictionaryEnd(ns, from: open.location) else { return nil }
            trailer = ns.substring(with: NSRange(location: open.location, length: end - open.location))
        }
        guard !trailer.contains("/Encrypt"),
              let size = firstMatch(#"/Size\s+(\d+)"#, in: trailer).flatMap(Int.init),
              let root = firstMatch(#"/Root\s+(\d+\s+\d+\s+R)"#, in: trailer) else { return nil }
        var extra = " /Root \(root)"
        if let info = firstMatch(#"/Info\s+(\d+\s+\d+\s+R)"#, in: trailer) { extra += " /Info \(info)" }
        if let id = firstMatch(#"/ID\s*(\[[^\]]*\])"#, in: trailer) { extra += " /ID \(id)" }

        var out = "\n"
        let base = ns.length + 1
        var offsets: [(ObjectText, Int)] = []
        for object in objects.sorted(by: { $0.number < $1.number }) {
            offsets.append((object, base + out.utf16.count - 1))
            out += "\(object.number) \(object.generation) obj\n\(object.text)\nendobj\n"
        }
        let xrefOffset = base + out.utf16.count - 1
        if classic {
            out += "xref\n"
            for (object, offset) in offsets {
                out += "\(object.number) 1\n" + String(format: "%010d %05d n \n", offset, object.generation)
            }
            out += "trailer\n<< /Size \(size)\(extra) /Prev \(prev) >>\nstartxref\n\(xrefOffset)\n%%EOF\n"
        } else {
            let own = size
            var entries = offsets.map { ($0.0.number, $0.1, $0.0.generation) }
            entries.append((own, xrefOffset, 0))
            var bytes: [UInt8] = []
            for (_, offset, gen) in entries {
                bytes.append(1)
                bytes += [UInt8(offset >> 24 & 0xFF), UInt8(offset >> 16 & 0xFF), UInt8(offset >> 8 & 0xFF), UInt8(offset & 0xFF)]
                bytes += [UInt8(gen >> 8 & 0xFF), UInt8(gen & 0xFF)]
            }
            let index = entries.map { "\($0.0) 1" }.joined(separator: " ")
            out += "\(own) 0 obj\n<< /Type /XRef /Size \(size + 1) /W [1 4 2] /Index [\(index)]\(extra) /Prev \(prev) /Length \(bytes.count) >>\nstream\n"
            out += String(decoding: bytes.map { UInt16($0) }, as: UTF16.self)
            out += "\nendstream\nendobj\nstartxref\n\(xrefOffset)\n%%EOF\n"
        }
        return out
    }

    static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[r])
    }
}
