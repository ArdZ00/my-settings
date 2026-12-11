import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Vision
import CPDFium
import ConversionKit
import NashiCore

// MARK: - Görselleştirme

extension PDFiumDocument {
    /// Sayfayı görüntü olarak çizer (açıklamalar dahil). `scale`: 1 = 72 dpi.
    public func render(page index: Int, scale: Double) throws -> CGImage {
        try withPage(index) { page in
            let w = max(1, Int((Double(FPDF_GetPageWidthF(page)) * scale).rounded()))
            let h = max(1, Int((Double(FPDF_GetPageHeightF(page)) * scale).rounded()))
            // Döndürülmüş sayfalarda genişlik/yükseklik yer değiştirir.
            let sideways = FPDFPage_GetRotation(page) % 2 == 1
            let (bw, bh) = sideways ? (h, w) : (w, h)
            return try renderBitmap(page: page, width: bw, height: bh)
        }
    }

    func renderBitmap(page: FPDF_PAGE, width: Int, height: Int) throws -> CGImage {
        guard let bitmap = FPDFBitmap_Create(Int32(width), Int32(height), 0) else { throw PDFEditError.failed("Bellek yetersiz.") }
        defer { FPDFBitmap_Destroy(bitmap) }
        _ = FPDFBitmap_FillRect(bitmap, 0, 0, Int32(width), Int32(height), 0xFFFF_FFFF)
        FPDF_RenderPageBitmap(bitmap, page, 0, 0, Int32(width), Int32(height), 0, Int32(FPDF_ANNOT))
        let stride = Int(FPDFBitmap_GetStride(bitmap))
        let data = Data(bytes: FPDFBitmap_GetBuffer(bitmap)!, count: stride * height)
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: stride,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw PDFEditError.failed("Sayfa görüntüsü oluşturulamadı.") }
        return image
    }

    /// Metin katmanı olmayan (taranmış olabilecek) sayfalar.
    public func pagesWithoutText() -> [Int] {
        (0..<pageCount).filter { index in
            (try? withPage(index) { page -> Bool in
                guard let tp = FPDFText_LoadPage(page) else { return true }
                defer { FPDFText_ClosePage(tp) }
                let n = Int(FPDFText_CountChars(tp))
                for i in 0..<n {
                    if let s = Unicode.Scalar(FPDFText_GetUnicode(tp, Int32(i))), !CharacterSet.whitespacesAndNewlines.contains(s) { return false }
                }
                return true
            }) ?? false
        }
    }

    /// Sayfaları PNG/JPG olarak dışa aktarır; dosyalar `folder` içine yeni adlarla yazılır.
    public func exportPages(_ pages: [Int], format: String, dpi: Double, baseName: String, to folder: URL,
                            token: CancellationToken, progress: (Double) -> Void) throws -> [URL] {
        var outputs: [URL] = []
        let type = format == "png" ? UTType.png : UTType.jpeg
        for (n, index) in pages.enumerated() {
            if token.isCancelled { throw PDFEditError.cancelled }
            let image = try render(page: index, scale: dpi / 72)
            let url = OutputNaming.freeURL(for: folder.appendingPathComponent(baseName).appendingPathExtension("pdf"),
                                           extension: format, suffix: " - Sayfa \(index + 1)", in: folder)
            guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else { throw PDFEditError.cannotSave }
            CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.9,
                                                     kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { throw PDFEditError.cannotSave }
            outputs.append(url)
            progress(Double(n + 1) / Double(pages.count))
        }
        return outputs
    }
}

// MARK: - OCR (Apple Vision, tamamen yerel)

public struct OCRWord: Sendable {
    public let text: String
    /// Görüntüde normalize kutu (0…1, sol alt başlangıç).
    public let box: CGRect
}

public struct OCRLine: Sendable {
    public let text: String
    public let box: CGRect
    public let words: [OCRWord]
}

public enum TextRecognizer {
    public static let preferredLanguages = ["tr-TR", "en-US"]

    public static var supportedLanguages: [String] {
        (try? VNRecognizeTextRequest().supportedRecognitionLanguages()) ?? []
    }

    /// Görüntüdeki metni satır ve kelime kutularıyla tanır.
    public static func recognize(_ image: CGImage, languages: [String] = preferredLanguages, accurate: Bool = true) throws -> [OCRLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = accurate ? .accurate : .fast
        request.usesLanguageCorrection = true
        let supported = Set(supportedLanguages)
        let langs = languages.filter { supported.contains($0) }
        if !langs.isEmpty { request.recognitionLanguages = langs }
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let text = candidate.string
            var words: [OCRWord] = []
            text.enumerateSubstrings(in: text.startIndex..., options: .byWords) { word, range, _, _ in
                guard let word, let box = try? candidate.boundingBox(for: range)?.boundingBox else { return }
                words.append(OCRWord(text: word, box: box))
            }
            // Noktalama kelime sayılmaz; kelime çıkmazsa satırı tek parça kullan.
            if words.isEmpty { words = [OCRWord(text: text, box: observation.boundingBox)] }
            return OCRLine(text: text, box: observation.boundingBox, words: words)
        }
        .sorted { a, b in
            abs(a.box.midY - b.box.midY) > min(a.box.height, b.box.height) / 2 ? a.box.midY > b.box.midY : a.box.minX < b.box.minX
        }
    }

    /// Görsel dosyasından metin (Aşama 3 için de kullanılır).
    public static func recognize(url: URL, languages: [String] = preferredLanguages) throws -> [OCRLine] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldAllowFloat: false] as CFDictionary)
        else { throw PDFEditError.failed("Görsel okunamadı: \(url.lastPathComponent)") }
        return try recognize(image, languages: languages)
    }
}

public struct OCRReport: Sendable {
    public var pages: [Int] = []
    public var words = 0
    /// Sayfa → tanınan metin.
    public var text: [Int: String] = [:]
}

extension PDFiumDocument {
    /// Sayfaları tanıyıp görünmez, seçilebilir/aranabilir metin katmanı ekler. Sayfanın görüntüsü değişmez.
    public func addOCRLayer(pages: [Int], dpi: Double = 300, languages: [String] = TextRecognizer.preferredLanguages,
                            token: CancellationToken, progress: (Double) -> Void) throws -> OCRReport {
        var report = OCRReport()
        let font = try self.font(.standard)
        for (n, index) in pages.enumerated() {
            if token.isCancelled { throw PDFEditError.cancelled }
            // Görüntü kilit dışında tanınır (Vision yavaş); yalnızca PDFium çağrıları kilitli.
            let (image, w, h) = try withPage(index) { page -> (CGImage, Int, Int) in
                let scale = dpi / 72
                var w = Int(Double(FPDF_GetPageWidthF(page)) * scale), h = Int(Double(FPDF_GetPageHeightF(page)) * scale)
                if FPDFPage_GetRotation(page) % 2 == 1 { swap(&w, &h) }
                return (try renderBitmap(page: page, width: w, height: h), w, h)
            }
            let lines = try TextRecognizer.recognize(image, languages: languages)
            if token.isCancelled { throw PDFEditError.cancelled }
            report.text[index] = lines.map(\.text).joined(separator: "\n")
            report.pages.append(index)
            try withPage(index, generate: true) { page in
                func toPage(_ x: Double, _ y: Double) -> SIMD2<Float> {
                    var px = 0.0, py = 0.0
                    _ = FPDF_DeviceToPage(page, 0, 0, Int32(w), Int32(h), 0, Int32(x.rounded()), Int32(y.rounded()), &px, &py)
                    return SIMD2(Float(px), Float(py))
                }
                // Her kelimeden sonra gerçek boşluk karakteri: kopyalanan/aranan metinde kelimeler ayrı kalır.
                let words = lines.flatMap { line in line.words.enumerated().map { ($0.element, $0.offset < line.words.count - 1) } }
                for (word, spaced) in words {
                    let b = word.box
                    // Vision: sol alt başlangıç; cihaz: sol üst.
                    let bl = toPage(b.minX * Double(w), (1 - b.minY) * Double(h))
                    let br = toPage(b.maxX * Double(w), (1 - b.minY) * Double(h))
                    let tl = toPage(b.minX * Double(w), (1 - b.maxY) * Double(h))
                    let xdir = br - bl, ydir = tl - bl
                    guard let object = FPDFPageObj_CreateTextObj(handle, font, 1) else { continue }
                    let wide = word.text.pdfWide
                    _ = wide.withUnsafeBufferPointer { FPDFText_SetText(object, $0.baseAddress) }
                    let natural = Float(objectBounds(object)?.width ?? 0)
                    guard natural > 0.001 else { FPDFPageObj_Destroy(object); continue }
                    if spaced {
                        let withSpace = (word.text + " ").pdfWide
                        _ = withSpace.withUnsafeBufferPointer { FPDFText_SetText(object, $0.baseAddress) }
                    }
                    let origin = bl + ydir * 0.15
                    var m = FS_MATRIX(a: xdir.x / natural, b: xdir.y / natural, c: ydir.x * 0.85, d: ydir.y * 0.85, e: origin.x, f: origin.y)
                    _ = FPDFPageObj_SetMatrix(object, &m)
                    _ = FPDFTextObj_SetTextRenderMode(object, FPDF_TEXTRENDERMODE_INVISIBLE)
                    FPDFPage_InsertObject(page, object)
                    report.words += 1
                }
            }
            progress(Double(n + 1) / Double(pages.count))
        }
        return report
    }

    /// Sayfanın düz metni (PDF metin katmanından).
    public func text(page index: Int) -> String {
        (try? withPage(index) { page -> String in
            guard let tp = FPDFText_LoadPage(page) else { return "" }
            defer { FPDFText_ClosePage(tp) }
            let n = FPDFText_CountChars(tp)
            return readUTF16 { buffer, bytes in
                guard let buffer else { return UInt(n + 1) * 2 }
                return UInt(FPDFText_GetText(tp, 0, n, buffer)) * 2
            }
        }) ?? ""
    }
}
