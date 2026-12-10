import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import NashiCore

/// Görsel ve PDF dosyalarından metin çıkarır (Apple Vision, tamamen yerel).
public struct ExtractedText: Sendable {
    public struct Section: Sendable {
        /// Kaynak dosya adı.
        public let source: String
        /// PDF sayfası (1'den başlar); görsellerde `nil`.
        public let page: Int?
        public let text: String
        /// Metin PDF'in kendi metin katmanından mı geldi (OCR değil)?
        public let fromTextLayer: Bool
    }
    public var sections: [Section] = []
    public var failures: [String] = []

    public var plainText: String {
        sections.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// Kaynak ve sayfa başlıklarıyla Markdown.
    public var markdown: String {
        let multipleSources = Set(sections.map(\.source)).count > 1
        var out: [String] = []
        var lastSource: String?
        for s in sections {
            if multipleSources, s.source != lastSource { out.append("# \(s.source)"); lastSource = s.source }
            if let page = s.page { out.append("\(multipleSources ? "##" : "#") Sayfa \(page)") }
            out.append(s.text.isEmpty ? "_(metin bulunamadı)_" : s.text)
        }
        return out.joined(separator: "\n\n") + "\n"
    }

    public var isEmpty: Bool { sections.allSatisfy { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }
}

public enum TextExtractor {
    public static func supports(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return false }
        return type.conforms(to: .image) || type.conforms(to: .pdf)
    }

    /// Satırları paragraflara ayırır: satır aralığı belirgin büyükse boş satır eklenir.
    public static func paragraphText(_ lines: [OCRLine]) -> String {
        guard !lines.isEmpty else { return "" }
        let heights = lines.map(\.box.height).sorted()
        let typical = heights[heights.count / 2]
        var out = lines[0].text
        for (prev, line) in zip(lines, lines.dropFirst()) {
            let gap = prev.box.minY - line.box.maxY
            out += gap > typical * 0.9 ? "\n\n" : "\n"
            out += line.text
        }
        return out
    }

    /// EXIF yönünü uygulayarak görseli okur (telefon fotoğrafları yan dönmesin).
    public static func orientedImage(_ url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw PDFEditError.failed("Görsel okunamadı: \(url.lastPathComponent)")
        }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let w = props?[kCGImagePropertyPixelWidth] as? Int ?? 0, h = props?[kCGImagePropertyPixelHeight] as? Int ?? 0
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceShouldCacheImmediately: true,
                                        kCGImageSourceThumbnailMaxPixelSize: max(w, h, 1)]
        if let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) { return image }
        if let image = CGImageSourceCreateImageAtIndex(source, 0, nil) { return image }
        throw PDFEditError.failed("Görsel okunamadı: \(url.lastPathComponent)")
    }

    /// Dosyalardan metin çıkarır. PDF'te metin katmanı olan sayfalar doğrudan okunur, diğerleri OCR'lanır
    /// (`forceOCR` ile hepsi OCR'lanır). Kaynak dosyalar değiştirilmez.
    public static func extract(_ urls: [URL], languages: [String] = TextRecognizer.preferredLanguages, forceOCR: Bool = false,
                               password: String? = nil, token: CancellationToken, progress: (Double, String) -> Void) throws -> ExtractedText {
        var result = ExtractedText()
        // İlerleme: dosya başına eşit pay, PDF'te sayfa başına bölünür.
        for (n, url) in urls.enumerated() {
            if token.isCancelled { throw PDFEditError.cancelled }
            let share = 1.0 / Double(urls.count), base = Double(n) * share
            let name = url.lastPathComponent
            progress(base, name)
            do {
                if UTType(filenameExtension: url.pathExtension.lowercased())?.conforms(to: .pdf) == true {
                    let data = try Data(contentsOf: url, options: .mappedIfSafe)
                    let doc = try PDFiumDocument(data: data, password: password)
                    let count = doc.pageCount
                    for page in 0..<count {
                        if token.isCancelled { throw PDFEditError.cancelled }
                        progress(base + share * Double(page) / Double(count), "\(name) – sayfa \(page + 1)/\(count)")
                        let layer = forceOCR ? "" : doc.text(page: page).replacingOccurrences(of: "\r\n", with: "\n")
                        if !layer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            result.sections.append(.init(source: name, page: page + 1, text: layer.trimmingCharacters(in: .whitespacesAndNewlines), fromTextLayer: true))
                        } else {
                            let image = try doc.render(page: page, scale: 300.0 / 72)
                            let lines = try TextRecognizer.recognize(image, languages: languages)
                            result.sections.append(.init(source: name, page: page + 1, text: paragraphText(lines), fromTextLayer: false))
                        }
                    }
                } else {
                    let lines = try TextRecognizer.recognize(try orientedImage(url), languages: languages)
                    result.sections.append(.init(source: name, page: nil, text: paragraphText(lines), fromTextLayer: false))
                }
            } catch PDFEditError.cancelled {
                throw PDFEditError.cancelled
            } catch {
                result.failures.append("\(name): \(error.localizedDescription)")
            }
        }
        progress(1, "")
        return result
    }
}
