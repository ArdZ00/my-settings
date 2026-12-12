import Foundation

/// Gömülebilen, Türkçe karakterleri içeren TrueType yazı tipi.
public struct PDFFontFace: Hashable, Identifiable, Sendable {
    public let name: String
    public let path: String
    public var id: String { path }

    public init(name: String, path: String) { self.name = name; self.path = path }

    private static let directory = "/System/Library/Fonts/Supplemental/"

    /// macOS ile gelen .ttf dosyaları (yalnızca bulunanlar).
    public static let all: [PDFFontFace] = [
        "Arial", "Arial Bold", "Arial Italic", "Arial Bold Italic",
        "Times New Roman", "Times New Roman Bold", "Times New Roman Italic", "Times New Roman Bold Italic",
        "Georgia", "Georgia Bold", "Verdana", "Verdana Bold",
        "Courier New", "Courier New Bold",
    ]
    .map { PDFFontFace(name: $0, path: directory + $0 + ".ttf") }
    .filter { FileManager.default.fileExists(atPath: $0.path) }

    public static var standard: PDFFontFace {
        all.first ?? PDFFontFace(name: "Arial", path: directory + "Arial.ttf")
    }

    /// Orijinal yazı tipi adına en yakın yedek (ör. "ABCDEF+TimesNewRomanPS-BoldMT" → Times New Roman Bold).
    public static func closest(to original: String) -> PDFFontFace {
        let name = original.split(separator: "+").last.map(String.init)?.lowercased() ?? ""
        let family: String
        if name.contains("times") || name.contains("serif") && !name.contains("sans") || name.contains("roman") {
            family = "Times New Roman"
        } else if name.contains("courier") || name.contains("mono") {
            family = "Courier New"
        } else if name.contains("georgia") {
            family = "Georgia"
        } else if name.contains("verdana") {
            family = "Verdana"
        } else {
            family = "Arial"
        }
        let bold = name.contains("bold") || name.contains("black") || name.contains("heavy") || name.contains("semibold")
        let italic = name.contains("italic") || name.contains("oblique")
        let wanted = family + (bold ? " Bold" : "") + (italic ? " Italic" : "")
        return all.first { $0.name == wanted }
            ?? all.first { $0.name == family + (bold ? " Bold" : "") }
            ?? all.first { $0.name == family }
            ?? standard
    }
}
