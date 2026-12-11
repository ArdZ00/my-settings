import Foundation

/// SRT ↔ WebVTT dönüşümü ve altyazıdan düz metin.
public enum SubtitleText {
    public struct Cue: Equatable, Sendable {
        public var start: Double
        public var end: Double
        public var text: String
    }

    public static func targets(for ext: String) -> [String] {
        switch ext.lowercased() {
        case "srt": return ["vtt", "txt"]
        case "vtt": return ["srt", "txt"]
        default: return []
        }
    }

    public static func convert(_ input: URL, to target: String) throws -> URL {
        let target = target.lowercased()
        guard targets(for: input.pathExtension).contains(target) else {
            throw ConversionError.notSupported("Altyazı yalnızca SRT, VTT ya da TXT'ye çevrilebilir.")
        }
        let cues = try parse(TextDecoding.string(from: Data(contentsOf: input)))
        guard !cues.isEmpty else { throw ConversionError.badInput("\(input.lastPathComponent) içinde altyazı bulunamadı.") }
        let text: String
        switch target {
        case "srt": text = srt(cues)
        case "vtt": text = vtt(cues)
        default: text = cues.map(\.text).joined(separator: "\n") + "\n"
        }
        return try TextDecoding.publish(text, for: input, extension: target)
    }

    /// SRT ve VTT'yi aynı ayrıştırıcı okur: "-->" içeren satır bir zaman satırıdır.
    public static func parse(_ source: String) -> [Cue] {
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        var cues: [Cue] = []
        var index = 0
        while index < lines.count {
            let line = lines[index]
            guard line.contains("-->") else { index += 1; continue }
            let parts = line.components(separatedBy: "-->")
            let startText = parts[0].trimmingCharacters(in: .whitespaces)
            let endText = parts[1].trimmingCharacters(in: .whitespaces).components(separatedBy: " ").first ?? ""
            index += 1
            var body: [String] = []
            while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
                body.append(lines[index]); index += 1
            }
            if let start = seconds(startText), let end = seconds(endText) {
                // VTT biçim etiketleri (<b>, <i>, <c.x>, <00:01.000>) düz metinde kaldırılır; SRT'de <b>/<i> geçerlidir.
                cues.append(Cue(start: start, end: end, text: body.joined(separator: "\n")))
            }
        }
        return cues
    }

    /// "01:02:03,456", "02:03.456" ya da "01:02:03.456" → saniye.
    static func seconds(_ text: String) -> Double? {
        let parts = text.replacingOccurrences(of: ",", with: ".").split(separator: ":").map(String.init)
        guard (2...3).contains(parts.count), let last = Double(parts.last!) else { return nil }
        let numbers = parts.dropLast().compactMap(Double.init)
        guard numbers.count == parts.count - 1 else { return nil }
        return numbers.reduce(0) { $0 * 60 + $1 } * 60 + last
    }

    static func stamp(_ value: Double, separator: String) -> String {
        let ms = Int((value * 1000).rounded())
        return String(format: "%02d:%02d:%02d%@%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, separator, ms % 1000)
    }

    static func srt(_ cues: [Cue]) -> String {
        cues.enumerated().map { i, cue in
            "\(i + 1)\n\(stamp(cue.start, separator: ",")) --> \(stamp(cue.end, separator: ","))\n\(strippedVTTTags(cue.text))\n"
        }.joined(separator: "\n")
    }

    static func vtt(_ cues: [Cue]) -> String {
        "WEBVTT\n\n" + cues.map { cue in
            "\(stamp(cue.start, separator: ".")) --> \(stamp(cue.end, separator: "."))\n\(cue.text)\n"
        }.joined(separator: "\n")
    }

    /// SRT'nin tanımadığı VTT etiketlerini (<c…>, <v …>, zaman etiketleri) kaldırır; <b>, <i>, <u> kalır.
    static func strippedVTTTags(_ text: String) -> String {
        text.replacingOccurrences(of: #"</?(c|v|ruby|rt|lang)(\.[^>\s]*)?[^>]*>|<\d[\d:.]*>"#, with: "", options: .regularExpression)
    }
}

/// Metin dosyalarını kodlamayı tahmin ederek okuma ve sonucu güvenle yazma.
public enum TextDecoding {
    /// UTF-8 (BOM'lu ya da değil), UTF-16 (BOM'lu), sonra Windows-1254 (Türkçe) ve Latin-1 denenir.
    public static func string(from data: Data) -> String {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { return String(decoding: data.dropFirst(3), as: UTF8.self) }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            if let text = String(data: data, encoding: .utf16) { return text }
        }
        if let text = String(data: data, encoding: .utf8) { return text }
        let turkish = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.windowsLatin5.rawValue)))
        if let text = String(data: data, encoding: turkish) { return text }
        return String(decoding: data, as: UTF8.self)
    }

    /// Metni UTF-8 olarak "<girdi adı>.<uzantı>" adıyla girdinin yanına yazar (çakışmasız).
    public static func publish(_ text: String, for input: URL, extension ext: String, suffix: String = "") throws -> URL {
        let scratch = try OutputNaming.scratchFolder()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let planned = OutputNaming.freeURL(for: input, extension: ext, suffix: suffix)
        let staged = scratch.appendingPathComponent(planned.lastPathComponent)
        try Data(text.utf8).write(to: staged)
        return try OutputNaming.move(staged, into: planned.deletingLastPathComponent())
    }
}
