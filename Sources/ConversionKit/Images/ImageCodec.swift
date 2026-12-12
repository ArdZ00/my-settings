import AppKit
import CoreImage
import Foundation
import ImageIO

/// Görsel okuma ve yazma.
///
/// Okuma: önce ImageIO (EXIF yönü uygulanarak, yani görsel ekranda göründüğü gibi);
/// ImageIO açamazsa AppKit (SVG gibi vektörler kendi boyutunda piksele çevrilir);
/// o da olmazsa ffmpeg ile ilk kare.
/// Yazma: macOS kodlayıcısı varsa ImageIO, yoksa (WebP) ffmpeg.
public enum ImageCodec {
    /// Kabul edilen en büyük kenar ve toplam piksel (bellek koruması).
    static let maxEdge = 32_000
    static let maxPixels = 200_000_000

    private static let ciContext = CIContext(options: [.cacheIntermediates: false])

    // MARK: Okuma

    public static func read(_ url: URL) throws -> CGImage {
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0 {
            if let image = try orientedImage(from: source) { return image }
        }
        if let image = NSImage(contentsOf: url), let cg = try rasterize(image) { return cg }
        if let ffmpeg = ToolLocator.find("ffmpeg") {
            let folder = try OutputNaming.scratchFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let frame = folder.appendingPathComponent("frame.png")
            try ToolProcess.run(ffmpeg, ["-v", "error", "-i", url.path, "-frames:v", "1", frame.path])
            if let source = CGImageSourceCreateWithURL(frame as CFURL, nil),
               let cg = CGImageSourceCreateImageAtIndex(source, 0, nil) { return cg }
        }
        throw ConversionError.badInput("\(url.lastPathComponent) bir görsel olarak açılamadı.")
    }

    /// İlk kareyi EXIF yönü uygulanmış olarak döndürür.
    static func orientedImage(from source: CGImageSource) throws -> CGImage? {
        guard let raw = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        guard raw.width <= maxEdge, raw.height <= maxEdge, raw.width * raw.height <= maxPixels else {
            throw ConversionError.badInput("Görsel çok büyük (\(raw.width)×\(raw.height) piksel).")
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.int32Value ?? 1
        guard (2...8).contains(orientation) else { return raw }
        // Yön, pikseller yeniden örneklenmeden (yalnızca döndürme/aynalama) uygulanır.
        let oriented = CIImage(cgImage: raw).oriented(forExifOrientation: orientation)
        let space = preservedColorSpace(raw)
        guard let result = ciContext.createCGImage(oriented, from: oriented.extent, format: .RGBA8, colorSpace: space) else {
            throw ConversionError.failed("Görselin yönü düzeltilemedi.")
        }
        return result
    }

    /// Vektör (SVG/PDF) ya da AppKit'in açabildiği görseli kendi boyutunda piksele çevirir.
    static func rasterize(_ image: NSImage) throws -> CGImage? {
        let size = image.size
        guard size.width.isFinite, size.height.isFinite, size.width >= 1, size.height >= 1 else { return nil }
        let width = Int(size.width.rounded()), height = Int(size.height.rounded())
        guard width <= maxEdge, height <= maxEdge, width * height <= maxPixels else {
            throw ConversionError.badInput("Görsel çok büyük (\(width)×\(height) piksel).")
        }
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let graphics = NSGraphicsContext(cgContext: context, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        image.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }

    /// Geniş renk alanları (Display P3, Adobe RGB) korunur; diğer her şey sRGB'ye çizilir.
    static func preservedColorSpace(_ image: CGImage) -> CGColorSpace {
        if let space = image.colorSpace, let name = space.name,
           [CGColorSpace.displayP3, CGColorSpace.adobeRGB1998].contains(name) { return space }
        return CGColorSpace(name: CGColorSpace.sRGB)!
    }

    /// Kaynağın meta verileri (EXIF, GPS, IPTC, TIFF …), yazmaya hazır hâlde: yön 1'e çekilir
    /// (pikseller zaten döndürüldü), piksel boyutları çıkarılır (yeni boyutu kodlayıcı yazar).
    public static func metadata(of url: URL) -> [CFString: Any]? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              var properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        for key in [kCGImagePropertyPixelWidth, kCGImagePropertyPixelHeight, kCGImagePropertyDepth,
                    kCGImagePropertyFileSize, kCGImagePropertyProfileName] {
            properties.removeValue(forKey: key)
        }
        properties[kCGImagePropertyOrientation] = 1
        if var tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            properties[kCGImagePropertyTIFFDictionary] = tiff
        }
        if var exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif.removeValue(forKey: kCGImagePropertyExifPixelXDimension)
            exif.removeValue(forKey: kCGImagePropertyExifPixelYDimension)
            properties[kCGImagePropertyExifDictionary] = exif
        }
        return properties
    }

    // MARK: Yazma

    /// `image` görselini `url` konumuna yazar. Dosya önce özel bir geçici klasörde oluşturulur
    /// ve sonra taşınır; `url` alınmışsa üzerine yazılmaz, "Ad 2" gibi boş bir ad seçilir.
    /// - Returns: Dosyanın gerçekte yazıldığı konum.
    @discardableResult
    public static func write(_ image: CGImage, to url: URL, quality: Double = 0.85,
                             metadata: [CFString: Any]? = nil, metadataSource: URL? = nil,
                             cancel: CancellationFlag = CancellationFlag()) throws -> URL {
        guard let format = ImageFormat(url: url), format != .svg else {
            throw ConversionError.notSupported("\(url.pathExtension.uppercased()) biçiminde görsel kaydedilemiyor.")
        }
        try cancel.throwIfCancelled()
        let folder = try OutputNaming.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let staged = folder.appendingPathComponent("image").appendingPathExtension(url.pathExtension.lowercased())
        try encode(image, format: format, to: staged, quality: quality, metadata: metadata, cancel: cancel)
        if !format.hasSystemEncoder, let metadataSource {
            // ffmpeg meta verileri taşımaz; ExifTool ile kaynaktan kopyalanır (varsa).
            try? copyMetadataWithExifTool(from: metadataSource, to: staged, cancel: cancel)
        }
        try cancel.throwIfCancelled()
        try OutputNaming.checkOutputs([staged])
        let folderURL = url.deletingLastPathComponent()
        let named = folder.appendingPathComponent(url.lastPathComponent)
        try FileManager.default.moveItem(at: staged, to: named)
        return try OutputNaming.move(named, into: folderURL)
    }

    /// Doğrudan verilen konuma kodlar (geçici dosyalar için; var olan dosyanın üzerine yazar).
    static func encode(_ image: CGImage, format: ImageFormat, to url: URL, quality: Double,
                       metadata: [CFString: Any]?, cancel: CancellationFlag) throws {
        let quality = max(0.01, min(1, quality))
        if format.hasSystemEncoder {
            guard let destination = CGImageDestinationCreateWithURL(url as CFURL, format.typeIdentifier as CFString, 1, nil) else {
                throw ConversionError.failed("\(format.rawValue.uppercased()) kodlayıcısı açılamadı.")
            }
            var properties = metadata ?? [:]
            properties[kCGImagePropertyOrientation] = 1
            if format.isLossy {
                // ImageIO'nun AVIF kodlayıcısı 1,0 kalitede başarısız olur; 0,99 en yüksek kalitedir.
                properties[kCGImageDestinationLossyCompressionQuality] = format == .avif ? min(quality, 0.99) : quality
            }
            CGImageDestinationAddImage(destination, image, properties as CFDictionary)
            guard CGImageDestinationFinalize(destination) else {
                throw ConversionError.failed("\(format.rawValue.uppercased()) dosyası yazılamadı.")
            }
            return
        }
        // WebP: önce kayıpsız PNG ara dosyası, sonra ffmpeg (libwebp).
        let ffmpeg = try ToolLocator.require("ffmpeg")
        let png = url.deletingLastPathComponent().appendingPathComponent("intermediate-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: png) }
        // ffmpeg ICC profilini taşımaz; renkler doğru görünsün diye ara görsel sRGB'ye çevrilir.
        try encode(try converted(image, to: CGColorSpace(name: CGColorSpace.sRGB)!), format: .png,
                   to: png, quality: 1, metadata: nil, cancel: cancel)
        var arguments = ["-v", "error", "-y", "-i", png.path, "-frames:v", "1"]
        switch format {
        case .webp: arguments += ["-c:v", "libwebp", "-quality", String(Int((quality * 100).rounded()))]
        default: throw ConversionError.notSupported("\(format.rawValue.uppercased()) için kodlayıcı yok.")
        }
        try ToolProcess.run(ffmpeg, arguments + [url.path], cancel: cancel)
    }

    /// Görseli verilen renk alanına çizer (zaten o alandaysa olduğu gibi döner).
    static func converted(_ image: CGImage, to space: CGColorSpace) throws -> CGImage {
        if image.colorSpace?.name == space.name { return image }
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw ConversionError.failed("Görsel renk alanı dönüştürülemedi.")
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let result = context.makeImage() else { throw ConversionError.failed("Görsel renk alanı dönüştürülemedi.") }
        return result
    }

    /// Yeni boyuta yüksek kaliteli yeniden örnekleme (renk alanı korunur).
    public static func scaled(_ image: CGImage, width: Int, height: Int) throws -> CGImage {
        guard (1...maxEdge).contains(width), (1...maxEdge).contains(height) else {
            throw ConversionError.badInput("Görsel boyutu 1 ile 32.000 piksel arasında olmalı.")
        }
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: preservedColorSpace(image),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw ConversionError.failed("Görsel boyutlandırılamadı.")
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let result = context.makeImage() else { throw ConversionError.failed("Görsel boyutlandırılamadı.") }
        return result
    }

    /// ExifTool ile EXIF, XMP ve IPTC'yi kopyalar; yön 1'e ayarlanır (pikseller zaten döndürüldü).
    static func copyMetadataWithExifTool(from source: URL, to output: URL, cancel: CancellationFlag) throws {
        guard let exiftool = ToolLocator.find("exiftool") else { return }
        try ToolProcess.run(URL(fileURLWithPath: "/usr/bin/perl"),
                            [exiftool.path, "-config", "", "-q", "-q", "-overwrite_original",
                             "-TagsFromFile", source.path, "-EXIF:all", "-XMP:all", "-IPTC:all",
                             "--Orientation", "-Orientation#=1", output.path], cancel: cancel)
    }
}
