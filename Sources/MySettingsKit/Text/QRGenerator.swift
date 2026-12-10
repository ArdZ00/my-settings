import Foundation
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import UniformTypeIdentifiers

public struct RGBAColor: Equatable, Sendable {
    public var r, g, b, a: Double
    public init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) { self.r = r; self.g = g; self.b = b; self.a = a }
    public static let black = RGBAColor(0, 0, 0), white = RGBAColor(1, 1, 1), clear = RGBAColor(0, 0, 0, 0)
    public var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
    /// Algılanan parlaklık (0…1).
    public var luminance: Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }
}

public enum QRCorrection: String, CaseIterable, Identifiable, Sendable {
    case low = "L", medium = "M", quartile = "Q", high = "H"
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .low: return "Düşük (%7)"
        case .medium: return "Orta (%15)"
        case .quartile: return "Yüksek (%25)"
        case .high: return "En yüksek (%30)"
        }
    }
}

public enum QRGeneratorError: LocalizedError {
    case empty, tooLong, lowContrast, failed
    public var errorDescription: String? {
        switch self {
        case .empty: return "QR kod için metin girin."
        case .tooLong: return "Metin QR koda sığmayacak kadar uzun. Kısaltın veya hata düzeltme düzeyini düşürün."
        case .lowContrast: return "Ön plan ile arka plan rengi arasındaki fark çok az; kod okunamaz. Daha koyu bir ön plan seçin."
        case .failed: return "QR kod oluşturulamadı."
        }
    }
}

/// QR içerik biçimleri.
public enum QRPayload {
    /// Wi-Fi ağı: telefon kamerası okutunca ağa katılmayı önerir.
    public static func wifi(ssid: String, password: String, security: String = "WPA", hidden: Bool = false) -> String {
        func esc(_ s: String) -> String {
            var out = ""
            for ch in s { if "\\;,:\"".contains(ch) { out.append("\\") }; out.append(ch) }
            return out
        }
        let type = password.isEmpty ? "nopass" : security
        return "WIFI:T:\(type);S:\(esc(ssid));" + (password.isEmpty ? "" : "P:\(esc(password));") + (hidden ? "H:true;" : "") + ";"
    }
}

public enum QRGenerator {
    /// Her modül tam sayı piksel; `quietZone` modül cinsinden kenar boşluğu.
    public static func image(for text: String, correction: QRCorrection = .medium, moduleSize: Int = 12, quietZone: Int = 4,
                             foreground: RGBAColor = .black, background: RGBAColor = .white) throws -> CGImage {
        guard !text.isEmpty else { throw QRGeneratorError.empty }
        if background.a > 0.5, abs(foreground.luminance - background.luminance) < 0.4 { throw QRGeneratorError.lowContrast }
        if background.a <= 0.5, foreground.luminance > 0.6 { throw QRGeneratorError.lowContrast }
        let modules = try self.modules(for: text, correction: correction)
        let count = modules.count
        let scale = max(1, moduleSize)
        let side = (count + quietZone * 2) * scale
        guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw QRGeneratorError.failed }
        ctx.setShouldAntialias(false)
        ctx.setFillColor(background.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        ctx.setFillColor(foreground.cgColor)
        for (row, line) in modules.enumerated() {
            for (col, dark) in line.enumerated() where dark {
                // CG koordinatı sol alttan başlar.
                let y = side - (row + quietZone + 1) * scale
                ctx.fill(CGRect(x: (col + quietZone) * scale, y: y, width: scale, height: scale))
            }
        }
        guard let image = ctx.makeImage() else { throw QRGeneratorError.failed }
        return image
    }

    /// Modül matrisi (satır satır, üstten), sessiz bölge olmadan.
    public static func modules(for text: String, correction: QRCorrection) throws -> [[Bool]] {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = correction.rawValue
        guard let output = filter.outputImage else { throw QRGeneratorError.tooLong }
        // CoreImage çıktısında 1 modül = 1 piksel ve 1 modüllük beyaz kenar var.
        let extent = output.extent.integral
        let w = Int(extent.width), h = Int(extent.height)
        var pixels = [UInt8](repeating: 255, count: w * h)
        let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
        pixels.withUnsafeMutableBytes { buffer in
            context.render(output, toBitmap: buffer.baseAddress!, rowBytes: w, bounds: extent, format: .L8, colorSpace: nil)
        }
        var rows: [[Bool]] = []
        for y in 0..<h {
            rows.append((0..<w).map { pixels[y * w + $0] < 128 })
        }
        // Dıştaki tamamen açık satır/sütunları kırp.
        while let first = rows.first, !first.contains(true) { rows.removeFirst() }
        while let last = rows.last, !last.contains(true) { rows.removeLast() }
        guard !rows.isEmpty else { throw QRGeneratorError.failed }
        let left = (0..<w).first { x in rows.contains { $0[x] } } ?? 0
        let right = (0..<w).last { x in rows.contains { $0[x] } } ?? w - 1
        return rows.map { Array($0[left...right]) }
    }
}

public enum ImageFileWriter {
    /// PNG/JPEG olarak yazar; yalnızca verilen adrese yazar (mevcut dosyanın üzerine yazma kararı çağırana ait).
    public static func write(_ image: CGImage, to url: URL, type: UTType = .png, dpi: Double = 72) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.92,
                                                 kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    }

    public static func pngData(_ image: CGImage, dpi: Double = 72) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }
}
