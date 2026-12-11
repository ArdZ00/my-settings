import AppKit
import Foundation
import ImageIO

/// Görsel → görsel / PDF dönüştürme. Orijinal dosyaya hiçbir zaman dokunulmaz;
/// çıktı aynı klasöre (ya da verilen klasöre) çakışmasız bir adla yazılır.
public enum ImageConversion {
    public static func convert(_ input: URL, to target: String, in directory: URL? = nil,
                               quality: Double = 0.85, keepMetadata: Bool = true,
                               cancel: CancellationFlag = CancellationFlag()) throws -> URL {
        try cancel.throwIfCancelled()
        let target = target.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        guard let source = ImageFormat(url: input), source.conversionTargets.contains(target) else {
            throw ConversionError.notSupported("\(input.pathExtension.uppercased()) → \(target.uppercased()) dönüşümü desteklenmiyor.")
        }
        let folder = directory ?? input.deletingLastPathComponent()
        if target == "pdf" {
            return try ImagePDF.make(from: [input], to: OutputNaming.freeURL(for: input, extension: "pdf", in: folder),
                                     cancel: cancel)
        }
        let image = try ImageCodec.read(input)
        try cancel.throwIfCancelled()
        let output = OutputNaming.freeURL(for: input, extension: target, in: folder)
        return try ImageCodec.write(image, to: output, quality: quality,
                                    metadata: keepMetadata ? ImageCodec.metadata(of: input) : nil,
                                    metadataSource: keepMetadata ? input : nil, cancel: cancel)
    }
}

/// Görsellerden PDF: her görsel bir sayfa; sayfa boyutu görselin kendi fiziksel boyutudur
/// (DPI bilgisi yoksa 72 DPI, yani 1 piksel = 1 punto).
public enum ImagePDF {
    @discardableResult
    public static func make(from inputs: [URL], to output: URL, cancel: CancellationFlag = CancellationFlag(),
                            progress: ((Double) -> Void)? = nil) throws -> URL {
        guard !inputs.isEmpty else { throw ConversionError.badInput("En az bir görsel seçin.") }
        let folder = try OutputNaming.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let staged = folder.appendingPathComponent(output.lastPathComponent)
        guard let consumer = CGDataConsumer(url: staged as CFURL),
              let context = CGContext(consumer: consumer, mediaBox: nil, nil) else {
            throw ConversionError.failed("PDF oluşturulamadı.")
        }
        for (index, input) in inputs.enumerated() {
            try cancel.throwIfCancelled()
            let image = try ImageCodec.read(input)
            var box = CGRect(origin: .zero, size: pageSize(for: input, image: image))
            context.beginPage(mediaBox: &box)
            context.interpolationQuality = .high
            context.draw(image, in: box)
            context.endPage()
            progress?(Double(index + 1) / Double(inputs.count))
        }
        context.closePDF()
        try cancel.throwIfCancelled()
        try OutputNaming.checkOutputs([staged])
        return try OutputNaming.move(staged, into: output.deletingLastPathComponent())
    }

    /// Görselin baskı boyutu (punto). DPI kaydı varsa ona göre, yoksa piksel = punto.
    static func pageSize(for url: URL, image: CGImage) -> CGSize {
        var dpiX = 72.0, dpiY = 72.0
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            if let x = (properties[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue, x >= 1 { dpiX = x }
            if let y = (properties[kCGImagePropertyDPIHeight] as? NSNumber)?.doubleValue, y >= 1 { dpiY = y }
            // Görsel EXIF yönüyle 90° döndürüldüyse yatay ve dikey DPI yer değiştirir.
            if let o = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue, (5...8).contains(o) {
                swap(&dpiX, &dpiY)
            }
        }
        // PDF sayfa sınırı 14.400 punto (200 inç).
        let width = min(14_400, Double(image.width) * 72 / dpiX)
        let height = min(14_400, Double(image.height) * 72 / dpiY)
        return CGSize(width: max(1, width), height: max(1, height))
    }
}

/// Hedef dosya boyutuna ya da kaliteye göre görsel sıkıştırma.
public enum ImageShrinker {
    public struct Result: Sendable {
        public let output: URL
        public let width: Int
        public let height: Int
    }

    /// Kayıplı biçimlerde kalite, hedefe ikili aramayla (en fazla 7 deneme) yaklaştırılır;
    /// en düşük kalitede bile hedef aşılıyorsa (ya da PNG gibi kayıpsız biçimlerde) çözünürlük,
    /// boyut oranına göre tahmin edilen ölçüde küçültülür.
    /// Hedef yoksa ve sonuç orijinalden büyük çıkarsa, aynı biçim ve boyutta orijinalin kopyası kaydedilir.
    public static func shrink(_ input: URL, quality: Double, targetBytes: Int64?, suffix: String = " - Compressed",
                              cancel: CancellationFlag = CancellationFlag()) throws -> Result {
        if let targetBytes, targetBytes <= 0 { throw ConversionError.badInput("Hedef boyut sıfırdan büyük olmalı.") }
        let sourceFormat = ImageFormat(url: input)
        let format: ImageFormat = {
            guard let sourceFormat, [.jpg, .png, .heic, .webp, .avif].contains(sourceFormat) else { return .jpg }
            if !sourceFormat.hasSystemEncoder && ToolLocator.find("ffmpeg") == nil { return .jpg }
            return sourceFormat
        }()
        let original = try ImageCodec.read(input)
        let metadata = ImageCodec.metadata(of: input)
        let folder = try OutputNaming.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let attempt = folder.appendingPathComponent("attempt").appendingPathExtension(format.rawValue)

        func encode(_ image: CGImage, _ q: Double) throws -> Int64 {
            try cancel.throwIfCancelled()
            try? FileManager.default.removeItem(at: attempt)
            try ImageCodec.encode(image, format: format, to: attempt, quality: q, metadata: metadata, cancel: cancel)
            return fileSize(attempt)
        }

        var image = original
        var chosenQuality = max(0.05, min(1, quality))
        var size = try encode(image, chosenQuality)

        if let target = targetBytes, size > target {
            if format.isLossy {
                // İkili arama: hedefe sığan en yüksek kalite.
                var low = 0.05, high = chosenQuality, best: Double?
                for _ in 0..<7 {
                    let mid = (low + high) / 2
                    if try encode(image, mid) <= target { best = mid; low = mid } else { high = mid }
                }
                if let best { chosenQuality = best; size = try encode(image, best) }
                else { chosenQuality = 0.05; size = try encode(image, 0.05) }
            }
            // Hâlâ büyükse çözünürlüğü küçült. Dosya boyutu yaklaşık piksel sayısıyla orantılıdır.
            var rounds = 0
            while size > target {
                rounds += 1
                guard rounds <= 12, image.width > 1, image.height > 1 else {
                    throw ConversionError.failed("İstenen dosya boyutuna inilemedi. Daha büyük bir hedef seçin.")
                }
                let factor = max(0.5, min(0.9, (Double(target) / Double(size)).squareRoot() * 0.95))
                let width = max(1, Int((Double(image.width) * factor).rounded()))
                let height = max(1, Int((Double(image.height) * factor).rounded()))
                image = try ImageCodec.scaled(original, width: width, height: height)
                size = try encode(image, chosenQuality)
            }
        }

        // Hedef yokken yeniden kodlama dosyayı büyüttüyse, orijinali olduğu gibi kullan.
        if targetBytes == nil, sourceFormat == format, image.width == original.width, image.height == original.height,
           size >= fileSize(input) {
            try FileManager.default.removeItem(at: attempt)
            try FileManager.default.copyItem(at: input.resolvingSymlinksInPath(), to: attempt)
        }
        if !format.hasSystemEncoder { try? ImageCodec.copyMetadataWithExifTool(from: input, to: attempt, cancel: cancel) }
        try cancel.throwIfCancelled()
        let name = OutputNaming.freeURL(for: input, extension: format.rawValue, suffix: suffix)
        let named = folder.appendingPathComponent(name.lastPathComponent)
        try FileManager.default.moveItem(at: attempt, to: named)
        let output = try OutputNaming.move(named, into: input.deletingLastPathComponent())
        return Result(output: output, width: image.width, height: image.height)
    }

    static func fileSize(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path))?[.size] as? NSNumber)?.int64Value ?? 0
    }
}
