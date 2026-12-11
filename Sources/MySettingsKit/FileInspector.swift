import AVFoundation
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import ConversionKit
import NashiCore

public struct InfoRow: Identifiable, Hashable, Sendable {
    public let key: String
    public let value: String
    public var id: String { key + "\u{1}" + value }
    public init(_ key: String, _ value: String) { self.key = key; self.value = value }
}

public struct InfoSection: Identifiable, Hashable, Sendable {
    public let title: String
    public var rows: [InfoRow]
    public var id: String { title }
    public init(_ title: String, _ rows: [InfoRow]) { self.title = title; self.rows = rows }
}

public struct FileReport: Sendable {
    public let url: URL
    public var sections: [InfoSection]
    /// ExifTool'un okuduğu tüm etiketler ("Grup:Etiket" → değer). ExifTool yoksa boş.
    public var metadata: [InfoRow]
    public var metadataError: String?
}

public enum FileInspector {
    public static func byteString(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB]
        return formatter.string(fromByteCount: bytes) + (bytes >= 1024 ? " (\(bytes.formatted()) bayt)" : "")
    }

    private static func dateString(_ date: Date?) -> String {
        guard let date else { return "—" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "tr_TR")
        f.dateStyle = .long
        f.timeStyle = .medium
        return f.string(from: date)
    }

    /// - Parameter exiftool: Uygulama paketindeki `exiftool` betiği; nil ise meta veri bölümü atlanır.
    public static func inspect(_ url: URL, exiftool: URL? = nil) async -> FileReport {
        var sections: [InfoSection] = [general(url)]
        let category = FileCategory.detect(url)
        if category == .image, let section = image(url) { sections.append(section) }
        if category == .video || category == .audio, let section = await media(url) { sections.append(section) }
        if category == .pdf, let section = pdf(url) { sections.append(section) }
        var report = FileReport(url: url, sections: sections, metadata: [], metadataError: nil)
        if let exiftool {
            do { report.metadata = try metadata(url, exiftool: exiftool) }
            catch { report.metadataError = error.localizedDescription }
        }
        return report
    }

    static func general(_ url: URL) -> InfoSection {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .totalFileAllocatedSizeKey, .creationDateKey,
                                         .contentModificationDateKey, .contentTypeKey, .isDirectoryKey]
        let v = try? url.resourceValues(forKeys: keys)
        var rows = [InfoRow("Ad", url.lastPathComponent)]
        if v?.isDirectory == true {
            rows.append(InfoRow("Tür", "Klasör"))
        } else {
            rows.append(InfoRow("Boyut", byteString(Int64(v?.fileSize ?? 0))))
            let type = v?.contentType
            rows.append(InfoRow("Biçim", [type?.localizedDescription, url.pathExtension.isEmpty ? nil : ".\(url.pathExtension.lowercased())"]
                .compactMap { $0 }.joined(separator: " · ")))
            if let id = type?.identifier { rows.append(InfoRow("Tür kimliği (UTI)", id)) }
        }
        rows.append(InfoRow("Oluşturulma", dateString(v?.creationDate)))
        rows.append(InfoRow("Değiştirilme", dateString(v?.contentModificationDate)))
        rows.append(InfoRow("Konum", url.deletingLastPathComponent().path))
        return InfoSection("Genel", rows)
    }

    static func image(_ url: URL) -> InfoSection? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        var rows: [InfoRow] = []
        if let size = ImageFiles.pixelSize(url) {
            rows.append(InfoRow("Çözünürlük", "\(size.width) × \(size.height) piksel"))
            let mp = Double(size.width * size.height) / 1_000_000
            rows.append(InfoRow("Megapiksel", String(format: "%.1f MP", mp)))
        }
        if let dpi = p[kCGImagePropertyDPIWidth] as? NSNumber { rows.append(InfoRow("DPI", "\(dpi.intValue)")) }
        if let model = p[kCGImagePropertyColorModel] as? String { rows.append(InfoRow("Renk modeli", model)) }
        if let profile = p[kCGImagePropertyProfileName] as? String { rows.append(InfoRow("Renk profili", profile)) }
        if let depth = p[kCGImagePropertyDepth] as? NSNumber { rows.append(InfoRow("Bit derinliği", "\(depth.intValue) bit")) }
        if let alpha = p[kCGImagePropertyHasAlpha] as? Bool { rows.append(InfoRow("Saydamlık", alpha ? "Var" : "Yok")) }
        let count = CGImageSourceGetCount(source)
        if count > 1 { rows.append(InfoRow("Kare/sayfa sayısı", "\(count)")) }
        if let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any],
           let taken = exif[kCGImagePropertyExifDateTimeOriginal] as? String { rows.append(InfoRow("Çekim tarihi", taken)) }
        if let tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            let camera = [tiff[kCGImagePropertyTIFFMake] as? String, tiff[kCGImagePropertyTIFFModel] as? String].compactMap { $0 }
            if !camera.isEmpty { rows.append(InfoRow("Kamera", camera.joined(separator: " "))) }
        }
        if let gps = p[kCGImagePropertyGPSDictionary] as? [CFString: Any],
           let lat = gps[kCGImagePropertyGPSLatitude] as? Double, let lon = gps[kCGImagePropertyGPSLongitude] as? Double {
            let ns = (gps[kCGImagePropertyGPSLatitudeRef] as? String) == "S" ? -1.0 : 1.0
            let ew = (gps[kCGImagePropertyGPSLongitudeRef] as? String) == "W" ? -1.0 : 1.0
            rows.append(InfoRow("Konum (GPS)", String(format: "%.5f, %.5f", lat * ns, lon * ew)))
        }
        return rows.isEmpty ? nil : InfoSection("Görsel", rows)
    }

    static func media(_ url: URL) async -> InfoSection? {
        let asset = AVURLAsset(url: url)
        var rows: [InfoRow] = []
        if let duration = try? await asset.load(.duration), duration.isNumeric {
            let s = Int(duration.seconds.rounded())
            rows.append(InfoRow("Süre", s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                                                  : String(format: "%d:%02d", s / 60, s % 60)))
        }
        if let video = try? await asset.loadTracks(withMediaType: .video).first {
            if let size = try? await video.load(.naturalSize), let t = try? await video.load(.preferredTransform) {
                let r = CGRect(origin: .zero, size: size).applying(t)
                rows.append(InfoRow("Çözünürlük", "\(Int(abs(r.width))) × \(Int(abs(r.height)))"))
            }
            if let fps = try? await video.load(.nominalFrameRate), fps > 0 { rows.append(InfoRow("Kare hızı", String(format: "%.2f fps", fps))) }
            if let rate = try? await video.load(.estimatedDataRate), rate > 0 { rows.append(InfoRow("Video bit hızı", "\(Int(rate / 1000)) kbps")) }
            if let codec = try? await video.load(.formatDescriptions).first { rows.append(InfoRow("Video kodeki", fourCC(CMFormatDescriptionGetMediaSubType(codec)))) }
        }
        if let audio = try? await asset.loadTracks(withMediaType: .audio).first {
            if let desc = try? await audio.load(.formatDescriptions).first {
                rows.append(InfoRow("Ses kodeki", fourCC(CMFormatDescriptionGetMediaSubType(desc))))
                if let basic = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee {
                    rows.append(InfoRow("Örnekleme hızı", "\(Int(basic.mSampleRate)) Hz"))
                    rows.append(InfoRow("Kanal", basic.mChannelsPerFrame == 1 ? "Mono" : basic.mChannelsPerFrame == 2 ? "Stereo" : "\(basic.mChannelsPerFrame)"))
                }
            }
            if let rate = try? await audio.load(.estimatedDataRate), rate > 0 { rows.append(InfoRow("Ses bit hızı", "\(Int(rate / 1000)) kbps")) }
        }
        return rows.isEmpty ? nil : InfoSection("Medya", rows)
    }

    private static func fourCC(_ code: FourCharCode) -> String {
        let chars = [24, 16, 8, 0].map { Character(UnicodeScalar(UInt8((code >> $0) & 0xFF))) }
        let text = String(chars).trimmingCharacters(in: .whitespaces)
        let names = ["avc1": "H.264", "hvc1": "HEVC (H.265)", "hev1": "HEVC (H.265)", "aac": "AAC", "mp4a": "AAC",
                     ".mp3": "MP3", "lpcm": "PCM", "alac": "Apple Lossless", "ap4h": "ProRes 4444", "apcn": "ProRes 422", "av01": "AV1"]
        return names[text] ?? text
    }

    static func pdf(_ url: URL) -> InfoSection? {
        guard let document = PDFDocument(url: url) else { return InfoSection("PDF", [InfoRow("Durum", "Açılamadı")]) }
        var rows = [InfoRow("Sayfa sayısı", "\(document.pageCount)")]
        rows.append(InfoRow("PDF sürümü", "\(document.majorVersion).\(document.minorVersion)"))
        rows.append(InfoRow("Şifreli", document.isEncrypted ? (document.isLocked ? "Evet (kilitli)" : "Evet") : "Hayır"))
        if let page = document.page(at: 0) {
            let b = page.bounds(for: .mediaBox)
            rows.append(InfoRow("Sayfa boyutu", String(format: "%.0f × %.0f pt (%.0f × %.0f mm)", b.width, b.height, b.width / 72 * 25.4, b.height / 72 * 25.4)))
        }
        let attributes = document.documentAttributes ?? [:]
        let named: [(PDFDocumentAttribute, String)] = [(.titleAttribute, "Başlık"), (.authorAttribute, "Yazar"),
                                                        (.subjectAttribute, "Konu"), (.creatorAttribute, "Oluşturan uygulama"),
                                                        (.producerAttribute, "Üretici")]
        for (key, label) in named { if let value = attributes[key] as? String, !value.isEmpty { rows.append(InfoRow(label, value)) } }
        let hasText = (0..<min(document.pageCount, 3)).contains { !(document.page(at: $0)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        rows.append(InfoRow("Metin katmanı", hasText ? "Var" : "Yok (taranmış olabilir)"))
        return InfoSection("PDF", rows)
    }

    /// ExifTool ile tüm meta veriler (salt okunur; dosya değiştirilmez).
    public static func metadata(_ url: URL, exiftool: URL) throws -> [InfoRow] {
        let result = try ToolProcess.run(URL(fileURLWithPath: "/usr/bin/perl"),
                                         [exiftool.path, "-config", "", "-j", "-G1", "-s", "-a", url.path])
        guard let rows = try JSONSerialization.jsonObject(with: result.standardOutput) as? [[String: Any]], let first = rows.first else {
            throw ConversionError.failed("Meta veriler okunamadı.")
        }
        return first.keys.sorted().compactMap { key in
            guard key != "SourceFile" else { return nil }
            let value = first[key].map { "\($0)" } ?? ""
            return InfoRow(key, value)
        }
    }
}
