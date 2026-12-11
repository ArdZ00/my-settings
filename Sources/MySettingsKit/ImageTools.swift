import Foundation
import ImageIO
import ConversionKit
import NashiCore

/// Desteklenen görsel uzantıları (sıkıştırma ve boyutlandırma).
public enum ImageFiles {
    public static let editable: Set<String> = ["jpg", "jpeg", "png", "webp", "heic", "heif", "tiff", "tif", "bmp"]
    public static func isEditable(_ url: URL) -> Bool { editable.contains(url.pathExtension.lowercased()) }

    public static func pixelSize(_ url: URL) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              var w = (p[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              var h = (p[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue else { return nil }
        // EXIF yönü 5–8: görüntü 90° döndürülmüş gösterilir.
        if let o = (p[kCGImagePropertyOrientation] as? NSNumber)?.intValue, (5...8).contains(o) { swap(&w, &h) }
        return (w, h)
    }

    public static func fileSize(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path))?[.size] as? NSNumber)?.int64Value ?? 0
    }
}

// MARK: - Sıkıştırma

public struct CompressionSettings: Equatable, Sendable {
    /// 0.05…1. PNG kayıpsızdır; kalite etkisizdir (hedef boyut varsa çözünürlük küçültülür).
    public var quality: Double = 0.75
    /// nil: yalnızca kalite ayarı uygulanır.
    public var targetBytes: Int64? = nil
    public init(quality: Double = 0.75, targetBytes: Int64? = nil) {
        self.quality = quality
        self.targetBytes = targetBytes
    }
}

public struct ImageJobResult: Equatable, Sendable {
    public let input: URL
    public let output: URL
    public let originalBytes: Int64
    public let newBytes: Int64
    public let originalSize: (width: Int, height: Int)?
    public let newSize: (width: Int, height: Int)?
    /// 0.35 → %35 küçüldü (negatifse büyüdü).
    public var savedFraction: Double { originalBytes > 0 ? 1 - Double(newBytes) / Double(originalBytes) : 0 }

    public static func == (a: Self, b: Self) -> Bool { a.input == b.input && a.output == b.output && a.newBytes == b.newBytes }
}

public enum ImageCompressor {
    /// Nashi'nin ImageEngine.compress fonksiyonunu kullanır: önce kalite düşürülür,
    /// hedefe ulaşılamazsa çözünürlük kademeli küçültülür. Çıktı: "<ad> - Compressed.<uzantı>".
    public static func compress(_ input: URL, settings: CompressionSettings,
                                token: CancellationToken = .init()) throws -> ImageJobResult {
        guard ImageFiles.isEditable(input) else {
            throw ConversionError.notSupported("\(input.lastPathComponent): bu görsel biçimi sıkıştırılamıyor.")
        }
        var options = OperationOptions()
        options.quality = max(0.05, min(1, settings.quality))
        options.targetBytes = settings.targetBytes
        let originalBytes = ImageFiles.fileSize(input)
        let originalSize = ImageFiles.pixelSize(input)
        guard let output = try ImageEngine.compress(input, options: options, token: token).first else {
            throw ConversionError.failed("Sıkıştırma çıktı üretmedi.")
        }
        return ImageJobResult(input: input, output: output,
                              originalBytes: originalBytes, newBytes: ImageFiles.fileSize(output),
                              originalSize: originalSize, newSize: ImageFiles.pixelSize(output))
    }
}

// MARK: - Boyutlandırma

public struct ResizePreset: Identifiable, Hashable, Sendable {
    public let name: String
    public let width: Int
    public let height: Int
    public var id: String { name }

    public static let all: [ResizePreset] = [
        .init(name: "4K (3840×2160)", width: 3840, height: 2160),
        .init(name: "Full HD (1920×1080)", width: 1920, height: 1080),
        .init(name: "HD (1280×720)", width: 1280, height: 720),
        .init(name: "Web (1600×1600)", width: 1600, height: 1600),
        .init(name: "Instagram kare (1080×1080)", width: 1080, height: 1080),
        .init(name: "Hikâye (1080×1920)", width: 1080, height: 1920),
        .init(name: "Küçük resim (320×320)", width: 320, height: 320),
    ]
}

public struct ResizeSettings: Equatable, Sendable {
    public enum Mode: String, CaseIterable, Sendable {
        /// Genişlik/yükseklik kutusuna sığdır (en-boy korunur) ya da tam boyut (korunmaz).
        case dimensions
        /// Yüzde ölçek.
        case percent
    }
    public var mode: Mode = .dimensions
    /// nil: o kenar serbest (diğerinden oranla hesaplanır).
    public var width: Int? = 1920
    public var height: Int? = 1080
    public var keepAspectRatio = true
    public var percent: Double = 50
    /// Küçük görselleri büyütme.
    public var allowUpscale = false
    /// nil: özgün biçim korunur. "jpg", "png", "heic", "webp", "tiff".
    public var outputFormat: String? = nil
    public var quality: Double = 0.9
    public init() {}
}

public enum ImageResizer {
    public static let outputFormats = ["jpg", "png", "heic", "webp", "tiff"]

    /// Hedef piksel boyutunu hesaplar (görsel okumadan, test edilebilir).
    public static func targetSize(original w: Int, _ h: Int, settings: ResizeSettings) -> (width: Int, height: Int) {
        guard w > 0, h > 0 else { return (max(1, w), max(1, h)) }
        var tw: Double, th: Double
        switch settings.mode {
        case .percent:
            let f = max(0.01, settings.percent / 100)
            tw = Double(w) * f; th = Double(h) * f
        case .dimensions:
            let bw = settings.width.map(Double.init), bh = settings.height.map(Double.init)
            switch (bw, bh) {
            case (nil, nil):
                tw = Double(w); th = Double(h)
            case let (bw?, nil):
                tw = bw; th = bw * Double(h) / Double(w)
            case let (nil, bh?):
                th = bh; tw = bh * Double(w) / Double(h)
            case let (bw?, bh?):
                if settings.keepAspectRatio {
                    let f = min(bw / Double(w), bh / Double(h))
                    tw = Double(w) * f; th = Double(h) * f
                } else {
                    tw = bw; th = bh
                }
            }
        }
        if !settings.allowUpscale, tw > Double(w) || th > Double(h) {
            // Oranı bozmadan özgün boyutla sınırla.
            let f = min(Double(w) / tw, Double(h) / th, 1)
            if settings.mode == .dimensions, !settings.keepAspectRatio, settings.width != nil, settings.height != nil {
                tw = min(tw, Double(w)); th = min(th, Double(h))
            } else {
                tw *= f; th *= f
            }
        }
        return (max(1, Int(tw.rounded())), max(1, Int(th.rounded())))
    }

    /// Çıktı: "<ad> - <G>x<Y>.<uzantı>" (orijinalin yanında, üzerine yazmaz).
    public static func resize(_ input: URL, settings: ResizeSettings,
                              token: CancellationToken = .init()) throws -> ImageJobResult {
        guard ImageFiles.isEditable(input) else {
            throw ConversionError.notSupported("\(input.lastPathComponent): bu görsel biçimi boyutlandırılamıyor.")
        }
        try token.check()
        let originalBytes = ImageFiles.fileSize(input)
        let image = try ImageEngine.load(input)
        let target = targetSize(original: image.width, image.height, settings: settings)
        try token.check()
        let resized = (target.width == image.width && target.height == image.height)
            ? image : try ImageEngine.resized(image, width: target.width, height: target.height)

        var ext = settings.outputFormat ?? input.pathExtension.lowercased()
        if ext == "jpeg" { ext = "jpg" }
        if ext == "heif" { ext = "heic" }
        if ext == "tif" { ext = "tiff" }
        if !outputFormats.contains(ext), ext != "bmp" { ext = "jpg" }
        let output = OutputNaming.freeURL(for: input, extension: ext, suffix: " - \(target.width)x\(target.height)")
        try ImageEngine.write(resized, to: output, quality: settings.quality, metadata: metadata(of: input), token: token)
        return ImageJobResult(input: input, output: output,
                              originalBytes: originalBytes, newBytes: ImageFiles.fileSize(output),
                              originalSize: (image.width, image.height), newSize: (target.width, target.height))
    }

    /// EXIF/GPS gibi meta verileri korur; görüntü zaten döndürüldüğü için yön ve
    /// eski piksel boyutları çıkarılır.
    private static func metadata(of url: URL) -> CFDictionary? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              var p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        for key in [kCGImagePropertyOrientation, kCGImagePropertyPixelWidth, kCGImagePropertyPixelHeight] { p.removeValue(forKey: key) }
        if var tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff.removeValue(forKey: kCGImagePropertyTIFFOrientation)
            p[kCGImagePropertyTIFFDictionary] = tiff
        }
        if var exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif.removeValue(forKey: kCGImagePropertyExifPixelXDimension)
            exif.removeValue(forKey: kCGImagePropertyExifPixelYDimension)
            p[kCGImagePropertyExifDictionary] = exif
        }
        return p as CFDictionary
    }
}
