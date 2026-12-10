import Foundation

/// Metin temizleme ve dönüştürme işlemleri. Hepsi saf fonksiyon; girdi değişmez, yeni metin döner.
public enum TextOperation: String, CaseIterable, Identifiable, Sendable {
    case joinWrappedLines, removeLineBreaks, collapseSpaces, trimLines, removeBlankLines, collapseBlankLines
    case upper, lower, title, sentence
    case sortAscending, sortDescending, dedupeLines, reverseLines, asciiFold

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .joinWrappedLines: return "Kırık satırları birleştir"
        case .removeLineBreaks: return "Tüm satır sonlarını kaldır"
        case .collapseSpaces: return "Fazla boşlukları sil"
        case .trimLines: return "Satır başı/sonu boşluklarını sil"
        case .removeBlankLines: return "Boş satırları sil"
        case .collapseBlankLines: return "Art arda boş satırları teke indir"
        case .upper: return "BÜYÜK HARF"
        case .lower: return "küçük harf"
        case .title: return "Her Kelime Büyük"
        case .sentence: return "Cümle düzeni"
        case .sortAscending: return "Satırları sırala (A→Z)"
        case .sortDescending: return "Satırları sırala (Z→A)"
        case .dedupeLines: return "Tekrarlanan satırları sil"
        case .reverseLines: return "Satır sırasını ters çevir"
        case .asciiFold: return "Türkçe karakterleri sadeleştir (ş→s)"
        }
    }

    public enum Group: String, CaseIterable, Sendable { case lines = "Satırlar ve boşluklar", letters = "Harf düzeni", order = "Sıralama" }

    public var group: Group {
        switch self {
        case .joinWrappedLines, .removeLineBreaks, .collapseSpaces, .trimLines, .removeBlankLines, .collapseBlankLines: return .lines
        case .upper, .lower, .title, .sentence, .asciiFold: return .letters
        case .sortAscending, .sortDescending, .dedupeLines, .reverseLines: return .order
        }
    }

    public func apply(_ text: String) -> String {
        switch self {
        case .joinWrappedLines: return TextCleaner.joinWrappedLines(text)
        case .removeLineBreaks: return TextCleaner.removeLineBreaks(text)
        case .collapseSpaces: return TextCleaner.collapseSpaces(text)
        case .trimLines: return TextCleaner.lines(text).map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
        case .removeBlankLines: return TextCleaner.lines(text).filter { !TextCleaner.isBlank($0) }.joined(separator: "\n")
        case .collapseBlankLines: return TextCleaner.collapseBlankLines(text)
        case .upper: return text.uppercased(with: TextCleaner.turkish)
        case .lower: return text.lowercased(with: TextCleaner.turkish)
        case .title: return TextCleaner.titleCase(text)
        case .sentence: return TextCleaner.sentenceCase(text)
        case .sortAscending: return TextCleaner.sortLines(text, descending: false)
        case .sortDescending: return TextCleaner.sortLines(text, descending: true)
        case .dedupeLines: return TextCleaner.dedupeLines(text, caseSensitive: true)
        case .reverseLines: return TextCleaner.lines(text).reversed().joined(separator: "\n")
        case .asciiFold: return TextCleaner.asciiFold(text)
        }
    }
}

public enum TextCleaner {
    public static let turkish = Locale(identifier: "tr_TR")

    /// Satırlara böler (\r\n, \r, \n ve Unicode satır ayırıcıları).
    public static func lines(_ text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: CharacterSet.newlines)
    }

    static func isBlank(_ line: String) -> Bool { line.trimmingCharacters(in: .whitespaces).isEmpty }

    /// PDF/OCR'dan gelen, satır ortasında kırılmış metni paragraflara dönüştürür.
    /// Boş satır paragraf sınırıdır. Satır sonundaki "keli-\nme" bölünmesi birleştirilir.
    public static func joinWrappedLines(_ text: String) -> String {
        paragraphs(text).map { paragraph -> String in
            var result = ""
            for raw in paragraph {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.isEmpty { continue }
                if result.isEmpty { result = line; continue }
                if let last = result.last, last == "-" || last == "\u{00AD}",
                   result.dropLast().last?.isLetter == true, line.first?.isLowercase == true {
                    result.removeLast()
                    result += line
                } else {
                    result += " " + line
                }
            }
            return result
        }
        .joined(separator: "\n\n")
    }

    /// Boş satırlarla ayrılmış paragraflar (her biri satır dizisi).
    static func paragraphs(_ text: String) -> [[String]] {
        var result: [[String]] = [], current: [String] = []
        for line in lines(text) {
            if isBlank(line) {
                if !current.isEmpty { result.append(current); current = [] }
            } else { current.append(line) }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    public static func removeLineBreaks(_ text: String) -> String {
        lines(text).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Satır içindeki art arda boşluk/sekmeleri tek boşluğa indirir; satır başı/sonunu kırpar.
    public static func collapseSpaces(_ text: String) -> String {
        lines(text).map { line in
            line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\u{00A0}" }).joined(separator: " ")
        }
        .joined(separator: "\n")
    }

    public static func collapseBlankLines(_ text: String) -> String {
        var out: [String] = []
        for line in lines(text) {
            if isBlank(line), let last = out.last, isBlank(last) { continue }
            out.append(isBlank(line) ? "" : line)
        }
        return out.joined(separator: "\n")
    }

    /// Türkçe kurallarıyla her kelimenin ilk harfi büyük (ilk → İlk, ırmak → Irmak).
    public static func titleCase(_ text: String) -> String {
        var result = "", atWordStart = true
        for ch in text.lowercased(with: turkish) {
            if ch.isLetter {
                result += atWordStart ? String(ch).uppercased(with: turkish) : String(ch)
                atWordStart = false
            } else {
                result.append(ch)
                // Kesme işareti kelime içinde kalır: İstanbul'da
                atWordStart = !(ch == "'" || ch == "’" || ch.isNumber)
            }
        }
        return result
    }

    /// Cümle başları büyük, gerisi küçük (Türkçe).
    public static func sentenceCase(_ text: String) -> String {
        var result = "", capitalizeNext = true
        for ch in text.lowercased(with: turkish) {
            if capitalizeNext, ch.isLetter {
                result += String(ch).uppercased(with: turkish)
                capitalizeNext = false
            } else {
                result.append(ch)
                if ".!?…".contains(ch) || ch.isNewline && result.dropLast().last?.isNewline == true { capitalizeNext = true }
            }
        }
        return result
    }

    /// Türkçe alfabe sırası (ç ğ ı ö ş ü doğru yerde), büyük/küçük harf duyarsız, sayılar doğal sırada.
    public static func sortLines(_ text: String, descending: Bool) -> String {
        let sorted = lines(text).sorted { a, b in
            let order = a.compare(b, options: [.caseInsensitive, .numeric], range: nil, locale: turkish)
            return descending ? order == .orderedDescending : order == .orderedAscending
        }
        return sorted.joined(separator: "\n")
    }

    /// İlk geçişi tutar. Boş satırlar korunur.
    public static func dedupeLines(_ text: String, caseSensitive: Bool) -> String {
        var seen = Set<String>()
        return lines(text).filter { line in
            if isBlank(line) { return true }
            let key = caseSensitive ? line : line.lowercased(with: turkish)
            return seen.insert(key).inserted
        }
        .joined(separator: "\n")
    }

    /// ç→c, ğ→g, ı→i, İ→I, ö→o, ş→s, ü→u ve diğer aksanlar.
    public static func asciiFold(_ text: String) -> String {
        let mapped = text.map { ch -> String in
            switch ch {
            case "ı": return "i"
            case "İ": return "I"
            default: return String(ch)
            }
        }.joined()
        return mapped.folding(options: .diacriticInsensitive, locale: turkish)
    }

    public struct Statistics: Equatable, Sendable {
        public let characters: Int
        public let charactersWithoutSpaces: Int
        public let words: Int
        public let lines: Int
        public let paragraphs: Int
        /// Dakika (dakikada 200 kelime).
        public var readingMinutes: Int { words == 0 ? 0 : max(1, Int((Double(words) / 200).rounded())) }
    }

    public static func statistics(_ text: String) -> Statistics {
        var words = 0
        text.enumerateSubstrings(in: text.startIndex..., options: [.byWords, .substringNotRequired]) { _, _, _, _ in words += 1 }
        return Statistics(characters: text.count,
                          charactersWithoutSpaces: text.filter { !$0.isWhitespace }.count,
                          words: words,
                          lines: text.isEmpty ? 0 : lines(text).count,
                          paragraphs: paragraphs(text).count)
    }
}
