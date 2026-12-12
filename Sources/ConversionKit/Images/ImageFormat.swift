import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Dönüştürme çarkının tanıdığı görsel biçimleri.
public enum ImageFormat: String, CaseIterable, Sendable {
    case jpg, png, webp, heic, tiff, avif, bmp, gif, svg

    /// Uzantıdan biçim ("jpeg" → jpg, "tif" → tiff, "heif" → heic). Görsel değilse nil.
    public init?(fileExtension: String) {
        let ext = fileExtension.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        switch ext {
        case "jpeg", "jpe": self = .jpg
        case "tif": self = .tiff
        case "heif": self = .heic
        default:
            guard let format = ImageFormat(rawValue: ext) else { return nil }
            self = format
        }
    }

    public init?(url: URL) { self.init(fileExtension: url.pathExtension) }

    var typeIdentifier: String {
        switch self {
        case .jpg: return UTType.jpeg.identifier
        case .png: return UTType.png.identifier
        case .webp: return UTType.webP.identifier
        case .heic: return UTType.heic.identifier
        case .tiff: return UTType.tiff.identifier
        case .avif: return "public.avif"
        case .bmp: return UTType.bmp.identifier
        case .gif: return UTType.gif.identifier
        case .svg: return UTType.svg.identifier
        }
    }

    /// Kayıplı sıkıştırma kullanan biçimler (kalite ayarı etkili).
    public var isLossy: Bool { [.jpg, .webp, .heic, .avif].contains(self) }

    /// macOS'un kendi kodlayıcısıyla yazılabiliyor mu? Değilse ffmpeg gerekir (WebP).
    public var hasSystemEncoder: Bool {
        (CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []).contains(typeIdentifier)
    }

    /// Dönüştürme çarkında kaynak olarak kabul edilen biçimler.
    public static let convertibleSources: [ImageFormat] = [.jpg, .png, .webp, .heic, .tiff, .svg, .avif, .bmp]
    /// Dönüştürme hedefleri (görsel biçimleri + "pdf"), çarktaki sırayla.
    static let targetOrder = ["jpg", "png", "webp", "heic", "tiff", "avif", "bmp", "pdf"]

    /// Bu görselin dönüştürülebileceği biçimler (kendisi hariç).
    public var conversionTargets: [String] {
        guard ImageFormat.convertibleSources.contains(self) else { return [] }
        return ImageFormat.targetOrder.filter { $0 != rawValue }
    }
}
