import Foundation
import CoreGraphics
import CPDFium

/// 0…1 aralığında RGBA renk.
public struct PDFColor: Hashable, Sendable {
    public var red, green, blue, alpha: Double
    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red; self.green = green; self.blue = blue; self.alpha = alpha
    }
    public static let black = PDFColor(red: 0, green: 0, blue: 0)

    init(_ c: RGBA) {
        self.init(red: Double(c.r) / 255, green: Double(c.g) / 255, blue: Double(c.b) / 255, alpha: Double(c.a) / 255)
    }
    var rgba: RGBA {
        func v(_ x: Double) -> UInt32 { UInt32((min(1, max(0, x)) * 255).rounded()) }
        return RGBA(r: v(red), g: v(green), b: v(blue), a: v(alpha))
    }
}

/// Sayfadaki gerçek bir metin nesnesi (PDF içerik akışındaki metin, açıklama değil).
public struct PDFTextItem: Identifiable, Hashable, Sendable {
    public let page: Int
    /// Sayfadaki üst düzey nesne sırası; belge değişince geçersizleşir.
    public let index: Int
    public let text: String
    /// Sayfa koordinatları (PDF kullanıcı alanı, sol alt köşe başlangıç).
    public let bounds: CGRect
    public let fontName: String
    public let fontEmbedded: Bool
    /// Görünen punto (dönüşüm matrisi hesaba katılmış).
    public let fontSize: Double
    public let color: PDFColor
    public var id: String { "\(page)-\(index)" }
}

public enum PDFFontChoice: Hashable, Sendable {
    /// Önce belgedeki orijinal yazı tipiyle dener; harfler yoksa en yakın yedeğe geçer.
    case original
    case face(PDFFontFace)
}

public struct PDFTextEditResult: Sendable {
    public let fontUsed: String
    public let keptOriginalFont: Bool
    /// Yeni genişlik / eski genişlik (1'den çok büyükse komşu metinle çakışabilir).
    public let widthRatio: Double
}

public struct PDFRedactionReport: Sendable, Equatable {
    public var removedTextObjects = 0
    public var splitTextObjects = 0
    public var maskedImages = 0
    public var removedImages = 0
    public var removedGraphics = 0
    public var removedAnnotations = 0
    public var substitutedFonts = 0

    public init() {}

    mutating func add(_ o: PDFRedactionReport) {
        removedTextObjects += o.removedTextObjects; splitTextObjects += o.splitTextObjects
        maskedImages += o.maskedImages; removedImages += o.removedImages
        removedGraphics += o.removedGraphics; removedAnnotations += o.removedAnnotations
        substitutedFonts += o.substitutedFonts
    }
}

// MARK: - Metin

extension PDFiumDocument {
    /// Sayfanın üst düzey metin nesneleri.
    public func textItems(page index: Int) throws -> [PDFTextItem] {
        try withPage(index) { page in
            guard let textPage = FPDFText_LoadPage(page) else { return [] }
            defer { FPDFText_ClosePage(textPage) }
            var items: [PDFTextItem] = []
            for i in 0..<Int(FPDFPage_CountObjects(page)) {
                guard let object = FPDFPage_GetObject(page, Int32(i)),
                      FPDFPageObj_GetType(object) == FPDF_PAGEOBJ_TEXT,
                      let bounds = objectBounds(object) else { continue }
                // Gömülü yazı tiplerinde boşluk glifi U+00A0 olarak geri okunabilir.
                let text = readUTF16 { FPDFTextObj_GetText(object, textPage, $0, $1) }.replacingOccurrences(of: "\u{00A0}", with: " ")
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                let font = FPDFTextObj_GetFont(object)
                items.append(PDFTextItem(
                    page: index, index: i, text: text, bounds: bounds,
                    fontName: font.map { PDFFontNameFix.displayName(Self.fontName($0)) } ?? "?",
                    fontEmbedded: font.map { FPDFFont_GetIsEmbedded($0) != 0 } ?? false,
                    fontSize: Self.effectiveSize(object),
                    color: PDFColor(fillColor(object))))
            }
            return items
        }
    }

    /// Metin nesnesinin içeriğini gerçekten değiştirir (eski nesne silinir, yenisi aynı yere yazılır).
    public func replaceText(_ item: PDFTextItem, with newText: String, font: PDFFontChoice = .original,
                            size: Double? = nil, color: PDFColor? = nil) throws -> PDFTextEditResult {
        try withPage(item.page, generate: true) { page in
            let object = try locate(item, on: page)
            let matrix = objectMatrix(object)
            let scale = Self.verticalScale(matrix)
            var rawSize: Float = 12
            _ = FPDFTextObj_GetFontSize(object, &rawSize)
            if let size { rawSize = Float(size / scale) }
            let rgba = color?.rgba ?? fillColor(object)
            let mode = FPDFTextObj_GetTextRenderMode(object)
            let oldWidth = objectBounds(object)?.width ?? 0
            let originalFont = FPDFTextObj_GetFont(object)

            var created: [FPDF_PAGEOBJECT] = []
            var used = ""
            var kept = false
            if case .original = font, let originalFont {
                created = try placeLines(newText, font: originalFont, size: rawSize, matrix: matrix, color: rgba, mode: mode, on: page, at: item.index)
                if verify(created, equal: newText, on: page), hasGlyphs(originalFont, for: newText, size: rawSize) {
                    used = Self.fontName(originalFont); kept = true
                } else {
                    remove(created, from: page); created = []
                }
            }
            if created.isEmpty {
                let face: PDFFontFace
                if case .face(let f) = font { face = f } else { face = PDFFontFace.closest(to: originalFont.map(Self.fontName) ?? "") }
                created = try placeLines(newText, font: self.font(face), size: rawSize, matrix: matrix, color: rgba, mode: mode, on: page, at: item.index)
                used = face.name
            }
            FPDFPage_RemoveObject(page, object)
            FPDFPageObj_Destroy(object)
            let newWidth = created.compactMap(objectBounds).map(\.width).max() ?? 0
            return PDFTextEditResult(fontUsed: used, keptOriginalFont: kept,
                                     widthRatio: oldWidth > 0 ? Double(newWidth / oldWidth) : 1)
        }
    }

    /// Metin nesnesini sayfadan siler.
    public func deleteText(_ item: PDFTextItem) throws {
        try withPage(item.page, generate: true) { page in
            let object = try locate(item, on: page)
            FPDFPage_RemoveObject(page, object)
            FPDFPageObj_Destroy(object)
        }
    }

    /// Sayfaya gerçek metin ekler. `origin`: ilk satırın taban çizgisi başlangıcı (sayfa koordinatı).
    public func addText(_ text: String, page index: Int, at origin: CGPoint, font face: PDFFontFace,
                        size: Double, color: PDFColor = .black) throws {
        try withPage(index, generate: true) { page in
            let rotation = Self.rotationMatrix(page)
            let matrix = FS_MATRIX(a: rotation.a, b: rotation.b, c: rotation.c, d: rotation.d,
                                   e: Float(origin.x), f: Float(origin.y))
            _ = try placeLines(text, font: self.font(face), size: Float(size), matrix: matrix,
                               color: color.rgba, mode: FPDF_TEXTRENDERMODE_FILL, on: page)
        }
    }

    // MARK: Yardımcılar

    func locate(_ item: PDFTextItem, on page: FPDF_PAGE) throws -> FPDF_PAGEOBJECT {
        guard item.index < Int(FPDFPage_CountObjects(page)),
              let object = FPDFPage_GetObject(page, Int32(item.index)),
              FPDFPageObj_GetType(object) == FPDF_PAGEOBJ_TEXT else { throw PDFEditError.objectNotFound }
        if let textPage = FPDFText_LoadPage(page) {
            defer { FPDFText_ClosePage(textPage) }
            let current = readUTF16 { FPDFTextObj_GetText(object, textPage, $0, $1) }.replacingOccurrences(of: "\u{00A0}", with: " ")
            guard current == item.text else { throw PDFEditError.objectNotFound }
        }
        return object
    }

    /// Her satır için bir metin nesnesi oluşturup sayfaya ekler.
    func placeLines(_ text: String, font: FPDF_FONT, size: Float, matrix: FS_MATRIX, color: RGBA,
                    mode: FPDF_TEXT_RENDERMODE, on page: FPDF_PAGE, at index: Int? = nil) throws -> [FPDF_PAGEOBJECT] {
        let lines = text.components(separatedBy: .newlines)
        // Satır aralığı, metnin "yukarı" yönünün tersine.
        let step = Float(1.2) * size
        var objects: [FPDF_PAGEOBJECT] = []
        for (n, line) in lines.enumerated() {
            guard let object = FPDFPageObj_CreateTextObj(handle, font, size) else { throw PDFEditError.failed("Metin nesnesi oluşturulamadı.") }
            let wide = line.pdfWide
            _ = wide.withUnsafeBufferPointer { FPDFText_SetText(object, $0.baseAddress) }
            var m = matrix
            m.e -= matrix.c * step * Float(n)
            m.f -= matrix.d * step * Float(n)
            _ = FPDFPageObj_SetMatrix(object, &m)
            _ = FPDFPageObj_SetFillColor(object, color.r, color.g, color.b, color.a)
            _ = FPDFTextObj_SetTextRenderMode(object, mode)
            insert(object, on: page, at: index.map { $0 + n })
            objects.append(object)
        }
        return objects
    }

    /// Yazı tipi istenen harfleri kodlayabildi mi? Nesnelerden geri okunan metin eşleşmeli.
    func verify(_ objects: [FPDF_PAGEOBJECT], equal text: String, on page: FPDF_PAGE) -> Bool {
        guard let textPage = FPDFText_LoadPage(page) else { return false }
        defer { FPDFText_ClosePage(textPage) }
        let read = objects.map { object in readUTF16 { FPDFTextObj_GetText(object, textPage, $0, $1) } }.joined()
        func squash(_ s: String) -> String { s.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.map(String.init).joined() }
        return squash(read) == squash(text)
    }

    /// Alt küme yazı tiplerinde istenen harfin glifi olmayabilir: kullanılmayan harflerin genişliği 0'dır.
    /// (FPDFFont_GetGlyphWidth, "glyph" olarak Unicode değeri alır.)
    func hasGlyphs(_ font: FPDF_FONT, for text: String, size: Float) -> Bool {
        for scalar in Set(text.unicodeScalars) where !CharacterSet.whitespacesAndNewlines.contains(scalar) {
            var width: Float = 0
            guard FPDFFont_GetGlyphWidth(font, scalar.value, 1, &width) != 0, width > 0.001 else { return false }
        }
        return true
    }

    /// Nesneyi verilen sıraya (metin çıkarma ve seçim sırası korunsun diye) ya da sona ekler.
    func insert(_ object: FPDF_PAGEOBJECT, on page: FPDF_PAGE, at index: Int?) {
        if let index, index >= 0, index <= Int(FPDFPage_CountObjects(page)),
           FPDFPage_InsertObjectAtIndex(page, object, index) != 0 { return }
        FPDFPage_InsertObject(page, object)
    }

    func index(of object: FPDF_PAGEOBJECT, on page: FPDF_PAGE) -> Int? {
        (0..<Int(FPDFPage_CountObjects(page))).first { FPDFPage_GetObject(page, Int32($0)) == object }
    }

    func remove(_ objects: [FPDF_PAGEOBJECT], from page: FPDF_PAGE) {
        for object in objects {
            FPDFPage_RemoveObject(page, object)
            FPDFPageObj_Destroy(object)
        }
    }

    static func fontName(_ font: FPDF_FONT) -> String {
        let length = FPDFFont_GetBaseFontName(font, nil, 0)
        guard length > 1 else { return "?" }
        var buffer = [CChar](repeating: 0, count: length)
        _ = FPDFFont_GetBaseFontName(font, &buffer, length)
        return String(cString: buffer)
    }

    static func verticalScale(_ m: FS_MATRIX) -> Double {
        let s = Double((m.c * m.c + m.d * m.d).squareRoot())
        return s > 0.0001 ? s : 1
    }

    static func effectiveSize(_ object: FPDF_PAGEOBJECT) -> Double {
        var size: Float = 0
        _ = FPDFTextObj_GetFontSize(object, &size)
        return (Double(size) * verticalScale(objectMatrix(object)) * 10).rounded() / 10
    }

    /// Sayfa döndürülmüşse (Rotate), ekrandaki "düz" yönü kullanıcı alanına çeviren matris.
    static func rotationMatrix(_ page: FPDF_PAGE) -> FS_MATRIX {
        switch FPDFPage_GetRotation(page) {
        case 1: return FS_MATRIX(a: 0, b: 1, c: -1, d: 0, e: 0, f: 0)
        case 2: return FS_MATRIX(a: -1, b: 0, c: 0, d: -1, e: 0, f: 0)
        case 3: return FS_MATRIX(a: 0, b: -1, c: 1, d: 0, e: 0, f: 0)
        default: return FS_MATRIX(a: 1, b: 0, c: 0, d: 1, e: 0, f: 0)
        }
    }
}

// MARK: - Görsel ekleme (imza, logo …)

extension PDFiumDocument {
    /// Görseli sayfa içeriğine gerçek görsel nesnesi olarak yerleştirir (saydamlık korunur).
    public func insertImage(_ image: CGImage, page index: Int, in rect: CGRect) throws {
        try withPage(index, generate: true) { page in
            let w = image.width, h = image.height
            guard let bitmap = FPDFBitmap_Create(Int32(w), Int32(h), 1) else { throw PDFEditError.failed("Görsel belleğe alınamadı.") }
            defer { FPDFBitmap_Destroy(bitmap) }
            let stride = Int(FPDFBitmap_GetStride(bitmap))
            guard let base = FPDFBitmap_GetBuffer(bitmap),
                  let ctx = CGContext(data: base, width: w, height: h, bitsPerComponent: 8, bytesPerRow: stride,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { throw PDFEditError.failed("Görsel çizilemedi.") }
            ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            // PDFium BGRA'yı önçarpımsız bekler.
            let px = base.assumingMemoryBound(to: UInt8.self)
            for y in 0..<h {
                for x in 0..<w {
                    let p = px + y * stride + x * 4
                    let a = Int(p[3])
                    if a > 0, a < 255 {
                        p[0] = UInt8(min(255, Int(p[0]) * 255 / a))
                        p[1] = UInt8(min(255, Int(p[1]) * 255 / a))
                        p[2] = UInt8(min(255, Int(p[2]) * 255 / a))
                    }
                }
            }
            guard let object = FPDFPageObj_NewImageObj(handle) else { throw PDFEditError.failed("Görsel nesnesi oluşturulamadı.") }
            var pageRef: FPDF_PAGE? = page
            guard FPDFImageObj_SetBitmap(&pageRef, 1, object, bitmap) != 0 else {
                FPDFPageObj_Destroy(object)
                throw PDFEditError.failed("Görsel PDF'e yazılamadı.")
            }
            var m = Self.placement(for: rect, rotation: Self.rotationMatrix(page))
            _ = FPDFPageObj_SetMatrix(object, &m)
            FPDFPage_InsertObject(page, object)
        }
    }

    /// Birim kareyi, döndürülmüş sayfada düz görünecek şekilde `rect` içine yerleştiren matris.
    static func placement(for rect: CGRect, rotation r: FS_MATRIX) -> FS_MATRIX {
        let sideways = abs(r.b) > 0.5
        let w = Float(sideways ? rect.height : rect.width), h = Float(sideways ? rect.width : rect.height)
        var m = FS_MATRIX(a: r.a * w, b: r.b * w, c: r.c * h, d: r.d * h, e: 0, f: 0)
        let xs = [0, m.a, m.c, m.a + m.c], ys = [0, m.b, m.d, m.b + m.d]
        m.e = Float(rect.minX) - xs.min()!
        m.f = Float(rect.minY) - ys.min()!
        return m
    }
}

// MARK: - Gerçek karartma (redaction)

extension PDFiumDocument {
    /// Dikdörtgenlerin altındaki metni, görsel piksellerini, vektörleri ve açıklamaları belgeden
    /// SİLER, yerine siyah kutu çizer. Sonunda bölgede metin kalmadığını doğrular.
    public func redact(page index: Int, rects: [CGRect]) throws -> PDFRedactionReport {
        guard !rects.isEmpty else { return PDFRedactionReport() }
        var report = PDFRedactionReport()
        try withPage(index, generate: true) { page in
            report = try redactObjects(on: page, rects: rects)
            for rect in rects {
                guard let box = FPDFPageObj_CreateNewRect(Float(rect.minX), Float(rect.minY), Float(rect.width), Float(rect.height)) else { continue }
                _ = FPDFPageObj_SetFillColor(box, 0, 0, 0, 255)
                _ = FPDFPath_SetDrawMode(box, Int32(FPDF_FILLMODE_WINDING), 0)
                FPDFPage_InsertObject(page, box)
            }
        }
        // Doğrulama: bölgelerde okunabilir karakter kalmamalı.
        try withPage(index) { page in
            guard let textPage = FPDFText_LoadPage(page) else { return }
            defer { FPDFText_ClosePage(textPage) }
            for i in 0..<Int(FPDFText_CountChars(textPage)) {
                let u = FPDFText_GetUnicode(textPage, Int32(i))
                guard let scalar = Unicode.Scalar(u), !CharacterSet.whitespacesAndNewlines.contains(scalar) else { continue }
                var box = FS_RECTF()
                guard FPDFText_GetLooseCharBox(textPage, Int32(i), &box) != 0 else { continue }
                let center = CGPoint(x: CGFloat(box.left + box.right) / 2, y: CGFloat(box.top + box.bottom) / 2)
                if rects.contains(where: { $0.insetBy(dx: 0.5, dy: 0.5).contains(center) }) {
                    throw PDFEditError.redactionVerificationFailed(page: index)
                }
            }
        }
        return report
    }

    private struct CharInfo {
        let index: Int
        let unicode: UInt32
        let origin: CGPoint
        let redacted: Bool
    }

    private func redactObjects(on page: FPDF_PAGE, rects: [CGRect]) throws -> PDFRedactionReport {
        var report = PDFRedactionReport()

        // 1) Karakter düzeyinde: hangi metin nesnelerinin hangi harfleri bölgede?
        var chars: [FPDF_PAGEOBJECT: [CharInfo]] = [:]
        if let textPage = FPDFText_LoadPage(page) {
            defer { FPDFText_ClosePage(textPage) }
            for i in 0..<Int(FPDFText_CountChars(textPage)) {
                guard let object = FPDFText_GetTextObject(textPage, Int32(i)) else { continue }  // üretilmiş boşluk
                var box = FS_RECTF()
                _ = FPDFText_GetLooseCharBox(textPage, Int32(i), &box)
                let rect = CGRect(x: CGFloat(box.left), y: CGFloat(box.bottom),
                                  width: CGFloat(box.right - box.left), height: CGFloat(box.top - box.bottom))
                var x = 0.0, y = 0.0
                _ = FPDFText_GetCharOrigin(textPage, Int32(i), &x, &y)
                chars[object, default: []].append(CharInfo(
                    index: i, unicode: FPDFText_GetUnicode(textPage, Int32(i)),
                    origin: CGPoint(x: x, y: y), redacted: Self.hits(rect, rects)))
            }
        }

        // 2) Üst düzey nesneler.
        var newRuns: [(object: FPDF_PAGEOBJECT, text: String, fontName: String, size: Float, matrix: FS_MATRIX, color: RGBA, mode: FPDF_TEXT_RENDERMODE)] = []
        for i in stride(from: Int(FPDFPage_CountObjects(page)) - 1, through: 0, by: -1) {
            guard let object = FPDFPage_GetObject(page, Int32(i)) else { continue }
            let bounds = objectBounds(object) ?? .null
            switch FPDFPageObj_GetType(object) {
            case FPDF_PAGEOBJ_TEXT:
                let info = chars[object] ?? []
                let fullyInside = Self.covered(bounds, rects)
                guard fullyInside || info.contains(where: \.redacted) else { continue }
                if fullyInside || info.allSatisfy(\.redacted) {
                    report.removedTextObjects += 1
                } else {
                    // Kısmen: kalan harf gruplarını aynı yazı tipiyle yeniden yaz.
                    report.splitTextObjects += 1
                    var size: Float = 12
                    _ = FPDFTextObj_GetFontSize(object, &size)
                    let matrix = objectMatrix(object), color = fillColor(object)
                    let mode = FPDFTextObj_GetTextRenderMode(object)
                    let font = FPDFTextObj_GetFont(object)
                    var run: [CharInfo] = []
                    var inserted = 0
                    func flush() throws {
                        defer { run = [] }
                        let text = String(String.UnicodeScalarView(run.compactMap { Unicode.Scalar($0.unicode) }))
                        guard let first = run.first, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                        var m = matrix
                        m.e = Float(first.origin.x); m.f = Float(first.origin.y)
                        guard let font, let created = FPDFPageObj_CreateTextObj(handle, font, size) else { return }
                        let wide = text.pdfWide
                        _ = wide.withUnsafeBufferPointer { FPDFText_SetText(created, $0.baseAddress) }
                        _ = FPDFPageObj_SetMatrix(created, &m)
                        _ = FPDFPageObj_SetFillColor(created, color.r, color.g, color.b, color.a)
                        _ = FPDFTextObj_SetTextRenderMode(created, mode)
                        insert(created, on: page, at: i + inserted)
                        inserted += 1
                        newRuns.append((created, text, Self.fontName(font), size, m, color, mode))
                    }
                    for c in info {
                        if c.redacted { try flush() } else { run.append(c) }
                    }
                    try flush()
                }
                FPDFPage_RemoveObject(page, object)
                FPDFPageObj_Destroy(object)

            case FPDF_PAGEOBJ_IMAGE:
                guard Self.touches(bounds, rects) else { continue }
                let m = objectMatrix(object)
                if Self.covered(bounds, rects) || abs(m.b) > 0.001 || abs(m.c) > 0.001 || !mask(object, matrix: m, rects: rects, page: page) {
                    FPDFPage_RemoveObject(page, object)
                    FPDFPageObj_Destroy(object)
                    report.removedImages += 1
                } else {
                    report.maskedImages += 1
                }

            case FPDF_PAGEOBJ_FORM:
                guard Self.touches(bounds, rects) else { continue }
                if Self.covered(bounds, rects) {
                    FPDFPage_RemoveObject(page, object)
                    FPDFPageObj_Destroy(object)
                    report.removedGraphics += 1
                } else {
                    report.add(redactInForm(object, rects: rects, chars: chars))
                }

            default:  // vektör, gölgelendirme
                if Self.covered(bounds, rects) {
                    FPDFPage_RemoveObject(page, object)
                    FPDFPageObj_Destroy(object)
                    report.removedGraphics += 1
                }
            }
        }

        // 3) Orijinal yazı tipi kalan harfleri kodlayamadıysa yedek yazı tipiyle yeniden yaz.
        if !newRuns.isEmpty, let textPage = FPDFText_LoadPage(page) {
            var failed: [Int] = []
            for (n, run) in newRuns.enumerated() {
                let read = readUTF16 { FPDFTextObj_GetText(run.object, textPage, $0, $1) }
                if read.filter({ !$0.isWhitespace }) != run.text.filter({ !$0.isWhitespace }) { failed.append(n) }
            }
            FPDFText_ClosePage(textPage)
            for n in failed {
                let run = newRuns[n]
                let position = index(of: run.object, on: page)
                FPDFPage_RemoveObject(page, run.object)
                FPDFPageObj_Destroy(run.object)
                _ = try placeLines(run.text, font: font(PDFFontFace.closest(to: run.fontName)), size: run.size,
                                   matrix: run.matrix, color: run.color, mode: run.mode, on: page, at: position)
                report.substitutedFonts += 1
            }
        }

        // 4) Bölgeye değen açıklamalar (not, vurgu, bağlantı, form alanı).
        for i in stride(from: Int(FPDFPage_GetAnnotCount(page)) - 1, through: 0, by: -1) {
            guard let annot = FPDFPage_GetAnnot(page, Int32(i)) else { continue }
            var r = FS_RECTF()
            let ok = FPDFAnnot_GetRect(annot, &r) != 0
            FPDFPage_CloseAnnot(annot)
            let rect = CGRect(x: CGFloat(min(r.left, r.right)), y: CGFloat(min(r.bottom, r.top)),
                              width: CGFloat(abs(r.right - r.left)), height: CGFloat(abs(r.top - r.bottom)))
            if ok, Self.touches(rect, rects), FPDFPage_RemoveAnnot(page, Int32(i)) != 0 {
                report.removedAnnotations += 1
            }
        }
        return report
    }

    /// Form XObject içi: bölgeye değen metin nesneleri bütünüyle, kapsanan görsel/vektörler silinir.
    private func redactInForm(_ form: FPDF_PAGEOBJECT, rects: [CGRect], chars: [FPDF_PAGEOBJECT: [CharInfo]]) -> PDFRedactionReport {
        var report = PDFRedactionReport()
        let fm = objectMatrix(form)
        for i in stride(from: Int(FPDFFormObj_CountObjects(form)) - 1, through: 0, by: -1) {
            guard let child = FPDFFormObj_GetObject(form, UInt(i)) else { continue }
            let local = objectBounds(child) ?? .null
            let bounds = local.isNull ? local : local.applying(CGAffineTransform(
                a: CGFloat(fm.a), b: CGFloat(fm.b), c: CGFloat(fm.c), d: CGFloat(fm.d), tx: CGFloat(fm.e), ty: CGFloat(fm.f)))
            let type = FPDFPageObj_GetType(child)
            var remove = false
            switch type {
            case FPDF_PAGEOBJ_TEXT:
                remove = (chars[child]?.contains(where: \.redacted) ?? false) || Self.covered(bounds, rects)
                if remove { report.removedTextObjects += 1 }
            case FPDF_PAGEOBJ_IMAGE:
                remove = Self.touches(bounds, rects)
                if remove { report.removedImages += 1 }
            case FPDF_PAGEOBJ_FORM:
                if Self.covered(bounds, rects) { remove = true; report.removedGraphics += 1 }
                else if Self.touches(bounds, rects) { report.add(redactInForm(child, rects: rects, chars: chars)) }
            default:
                remove = Self.covered(bounds, rects)
                if remove { report.removedGraphics += 1 }
            }
            if remove, FPDFFormObj_RemoveObject(form, child) != 0 {
                FPDFPageObj_Destroy(child)
            }
        }
        return report
    }

    /// Eksenle hizalı görselde bölgeye düşen pikselleri siyaha boyar.
    private func mask(_ object: FPDF_PAGEOBJECT, matrix m: FS_MATRIX, rects: [CGRect], page: FPDF_PAGE) -> Bool {
        guard let bitmap = FPDFImageObj_GetBitmap(object) else { return false }
        defer { FPDFBitmap_Destroy(bitmap) }
        let w = Int(FPDFBitmap_GetWidth(bitmap)), h = Int(FPDFBitmap_GetHeight(bitmap))
        let stride = Int(FPDFBitmap_GetStride(bitmap))
        let format = FPDFBitmap_GetFormat(bitmap)
        let bpp: Int
        switch format {
        case Int32(FPDFBitmap_Gray): bpp = 1
        case Int32(FPDFBitmap_BGR): bpp = 3
        case Int32(FPDFBitmap_BGRx), Int32(FPDFBitmap_BGRA): bpp = 4
        default: return false
        }
        guard w > 0, h > 0, abs(m.a) > 0.0001, abs(m.d) > 0.0001, let base = FPDFBitmap_GetBuffer(bitmap) else { return false }
        let px = base.assumingMemoryBound(to: UInt8.self)
        for rect in rects {
            // Sayfa → birim kare (u, v) → piksel (v yukarı, satır aşağı).
            let u0 = (Float(rect.minX) - m.e) / m.a, u1 = (Float(rect.maxX) - m.e) / m.a
            let v0 = (Float(rect.minY) - m.f) / m.d, v1 = (Float(rect.maxY) - m.f) / m.d
            let x0 = max(0, Int((min(u0, u1) * Float(w)).rounded(.down)))
            let x1 = min(w, Int((max(u0, u1) * Float(w)).rounded(.up)))
            let y0 = max(0, Int(((1 - max(v0, v1)) * Float(h)).rounded(.down)))
            let y1 = min(h, Int(((1 - min(v0, v1)) * Float(h)).rounded(.up)))
            guard x0 < x1, y0 < y1 else { continue }
            for y in y0..<y1 {
                let row = px + y * stride
                for x in x0..<x1 {
                    let p = row + x * bpp
                    for k in 0..<bpp { p[k] = 0 }
                    if format == Int32(FPDFBitmap_BGRA) { p[3] = 255 }
                }
            }
        }
        var pageRef: FPDF_PAGE? = page
        return FPDFImageObj_SetBitmap(&pageRef, 1, object, bitmap) != 0
    }

    /// Harf/nesne kutusu bölgeyle anlamlı ölçüde (merkezi içeride ya da alanının ≥%30'u) kesişiyor mu?
    static func hits(_ box: CGRect, _ rects: [CGRect]) -> Bool {
        guard !box.isNull else { return false }
        let center = CGPoint(x: box.midX, y: box.midY)
        let area = max(box.width * box.height, 0.0001)
        return rects.contains { r in
            if r.contains(center) { return true }
            let i = r.intersection(box)
            return !i.isNull && i.width * i.height >= area * 0.3
        }
    }

    /// Görsel, form ve açıklamalar için: en ufak kesişme yeterli.
    static func touches(_ box: CGRect, _ rects: [CGRect]) -> Bool {
        !box.isNull && rects.contains { $0.intersects(box) }
    }

    static func covered(_ box: CGRect, _ rects: [CGRect]) -> Bool {
        guard !box.isNull else { return false }
        return rects.contains { $0.insetBy(dx: -0.5, dy: -0.5).contains(box) }
    }
}
