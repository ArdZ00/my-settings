import Foundation
import CoreGraphics
import CoreText

/// Metni görsele çevirir (CoreText). Yazı tipi adı aile veya PostScript adı olabilir.
public struct TextImageStyle: Equatable, Sendable {
    public enum Alignment: String, CaseIterable, Identifiable, Sendable {
        case left = "Sola", center = "Ortaya", right = "Sağa"
        public var id: String { rawValue }
        var ct: CTTextAlignment { self == .left ? .left : self == .center ? .center : .right }
    }
    public var fontName: String = "Helvetica Neue"
    public var fontSize: Double = 48
    public var bold = false
    public var italic = false
    public var color: RGBAColor = .black
    /// `nil` = saydam arka plan.
    public var background: RGBAColor? = .white
    public var padding: Double = 32
    public var alignment: Alignment = .left
    /// Satır uzunluğu sınırı (nokta); `nil` = yalnızca elle satır sonu.
    public var maxWidth: Double? = nil
    public var lineSpacing: Double = 1.15
    /// 2 = Retina netliği.
    public var scale: Double = 2
    public init() {}
}

public enum TextImageRenderer {
    public static func font(_ style: TextImageStyle) -> CTFont {
        var font = CTFontCreateWithName(style.fontName as CFString, style.fontSize, nil)
        var traits: CTFontSymbolicTraits = []
        if style.bold { traits.insert(.traitBold) }
        if style.italic { traits.insert(.traitItalic) }
        if !traits.isEmpty, let styled = CTFontCreateCopyWithSymbolicTraits(font, style.fontSize, nil, traits, traits) { font = styled }
        return font
    }

    static func attributed(_ text: String, _ style: TextImageStyle) -> NSAttributedString {
        var alignment = style.alignment.ct
        var multiple = CGFloat(style.lineSpacing)
        // Değerlerin adresleri CTParagraphStyleCreate süresince geçerli kalmalı.
        let paragraph = withUnsafePointer(to: &alignment) { a in
            withUnsafePointer(to: &multiple) { m in
                let settings = [
                    CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: a),
                    CTParagraphStyleSetting(spec: .lineHeightMultiple, valueSize: MemoryLayout<CGFloat>.size, value: m),
                ]
                return CTParagraphStyleCreate(settings, settings.count)
            }
        }
        return NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font(style),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): style.color.cgColor,
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraph,
        ])
    }

    /// Görselin nokta cinsinden boyutu (ölçek uygulanmadan).
    public static func size(of text: String, style: TextImageStyle) -> CGSize {
        let framesetter = CTFramesetterCreateWithAttributedString(attributed(text.isEmpty ? " " : text, style))
        let limit = CGSize(width: style.maxWidth ?? .greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        let fit = CTFramesetterSuggestFrameSizeWithConstraints(framesetter, CFRange(location: 0, length: 0), nil, limit, nil)
        let width = style.maxWidth ?? ceil(fit.width)
        return CGSize(width: ceil(width) + style.padding * 2, height: ceil(fit.height) + style.padding * 2)
    }

    public static func render(_ text: String, style: TextImageStyle) throws -> CGImage {
        let content = text.isEmpty ? " " : text
        let size = self.size(of: content, style: style)
        let scale = max(0.25, style.scale)
        let pw = Int((size.width * scale).rounded(.up)), ph = Int((size.height * scale).rounded(.up))
        guard pw * ph < 400_000_000 else { throw PDFEditError.failed("Görsel çok büyük olur. Yazı boyutunu veya ölçeği küçültün.") }
        guard let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw PDFEditError.failed("Görsel oluşturulamadı.") }
        ctx.scaleBy(x: scale, y: scale)
        if let bg = style.background {
            ctx.setFillColor(bg.cgColor)
            ctx.fill(CGRect(origin: .zero, size: size))
        }
        let framesetter = CTFramesetterCreateWithAttributedString(attributed(content, style))
        let box = CGRect(x: style.padding, y: style.padding, width: size.width - style.padding * 2, height: size.height - style.padding * 2)
        // Yuvarlama payı: son satırın kesilmemesi için kutu biraz yüksek tutulur, metin üste dayanır.
        let path = CGPath(rect: box.insetBy(dx: 0, dy: -1).offsetBy(dx: 0, dy: 1), transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        ctx.textMatrix = .identity
        CTFrameDraw(frame, ctx)
        guard let image = ctx.makeImage() else { throw PDFEditError.failed("Görsel oluşturulamadı.") }
        return image
    }

    /// Sistemde kurulu yazı tipi aileleri (alfabetik, Türkçe sıralama).
    public static func fontFamilies() -> [String] {
        let names = (CTFontManagerCopyAvailableFontFamilyNames() as? [String]) ?? []
        return names.filter { !$0.hasPrefix(".") }
            .sorted { $0.compare($1, options: .caseInsensitive, range: nil, locale: Locale(identifier: "tr_TR")) == .orderedAscending }
    }
}
