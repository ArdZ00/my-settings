import Foundation

/// Ses ve video dönüşümleri (ffmpeg). Ayarlar, kaliteyi korurken makul dosya boyutu
/// verecek şekilde seçilmiştir. Orijinal dosyaya dokunulmaz.
public enum MediaConverter {
    public static let audioFormats = ["mp3", "m4a", "wav", "flac", "ogg", "opus", "aiff", "wma"]
    public static let videoFormats = ["mp4", "mov", "mkv", "webm", "avi", "wmv", "gif"]

    /// Kaynak biçime göre dönüştürme hedefleri (çarktaki sırayla).
    public static func targets(for ext: String) -> [String] {
        let ext = normalized(ext)
        if audioFormats.contains(ext) { return audioFormats.filter { $0 != ext } }
        if ext == "gif" { return ["mp4", "mov", "mkv", "webm", "avi", "wmv"] }
        if videoFormats.contains(ext) || ext == "m4v" {
            return videoFormats.filter { $0 != ext } + ["mp3", "m4a", "wav", "flac", "ogg"]
        }
        return []
    }

    static func normalized(_ ext: String) -> String {
        let e = ext.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return e == "aif" ? "aiff" : e
    }

    /// Dosyanın süresi ve akışları (ffprobe).
    public struct Probe: Sendable {
        public var duration: Double?
        public var hasVideo = false
        public var hasAudio = false
    }

    public static func probe(_ input: URL, cancel: CancellationFlag = CancellationFlag()) throws -> Probe {
        let ffprobe = try ToolLocator.require("ffprobe")
        let output = try ToolProcess.run(ffprobe, ["-v", "error", "-print_format", "json", "-show_format", "-show_streams", input.path],
                                         cancel: cancel)
        guard let json = try JSONSerialization.jsonObject(with: output.standardOutput) as? [String: Any] else {
            throw ConversionError.badInput("\(input.lastPathComponent) okunamadı.")
        }
        var probe = Probe()
        for stream in json["streams"] as? [[String: Any]] ?? [] {
            let type = stream["codec_type"] as? String
            // Albüm kapağı (attached_pic) gerçek bir video akışı sayılmaz.
            let isCover = ((stream["disposition"] as? [String: Any])?["attached_pic"] as? Int) == 1
            if type == "video", !isCover { probe.hasVideo = true }
            if type == "audio" { probe.hasAudio = true }
        }
        probe.duration = ((json["format"] as? [String: Any])?["duration"] as? String).flatMap(Double.init)
        return probe
    }

    // MARK: Dönüştürme

    public static func convert(_ input: URL, to target: String, cancel: CancellationFlag = CancellationFlag(),
                               progress: ((Double?) -> Void)? = nil) throws -> URL {
        let target = normalized(target)
        guard targets(for: input.pathExtension).contains(target) else {
            throw ConversionError.notSupported("\(input.pathExtension.uppercased()) → \(target.uppercased()) dönüşümü desteklenmiyor.")
        }
        let info = try probe(input, cancel: cancel)
        var arguments = ["-i", input.path]
        if audioFormats.contains(target) {
            guard info.hasAudio else { throw ConversionError.badInput("\(input.lastPathComponent) ses içermiyor.") }
            arguments += ["-map", "0:a:0", "-vn"] + audioCodec(for: target)
        } else if target == "gif" {
            guard info.hasVideo else { throw ConversionError.badInput("\(input.lastPathComponent) görüntü içermiyor.") }
            // İki geçişli palet: önce videoya özel 256 renklik palet, sonra titreşimli (dither) uygulama.
            let prepare = "fps=15,scale='min(960,iw)':-2:flags=lanczos,setsar=1"
            arguments += ["-filter_complex", "[0:v:0]\(prepare),split[a][b];[a]palettegen=stats_mode=diff[p];[b][p]paletteuse=dither=sierra2_4a",
                          "-an", "-loop", "0"]
        } else {
            guard info.hasVideo else { throw ConversionError.badInput("\(input.lastPathComponent) görüntü içermiyor.") }
            arguments += ["-map", "0:v:0", "-map", "0:a:0?"] + videoCodec(for: target)
        }
        arguments += ["-map_metadata", "0"]
        return try render(arguments, input: input, outputExtension: target, suffix: "", duration: info.duration,
                          cancel: cancel, progress: progress)
    }

    /// Videonun sesini kaldırır; görüntü yeniden kodlanmaz: "<ad> Muted.<uzantı>".
    public static func mute(_ input: URL, cancel: CancellationFlag = CancellationFlag(),
                            progress: ((Double?) -> Void)? = nil) throws -> URL {
        let info = try probe(input, cancel: cancel)
        guard info.hasVideo else { throw ConversionError.badInput("\(input.lastPathComponent) bir video değil.") }
        return try render(["-i", input.path, "-map", "0:v:0", "-c:v", "copy", "-an", "-map_metadata", "0"],
                          input: input, outputExtension: normalized(input.pathExtension), suffix: " Muted",
                          duration: info.duration, cancel: cancel, progress: progress)
    }

    static func audioCodec(for format: String) -> [String] {
        switch format {
        case "mp3": return ["-c:a", "libmp3lame", "-q:a", "2"]                 // ~190 kb/s VBR
        case "m4a": return ["-c:a", "aac", "-b:a", "256k"]
        case "wav": return ["-c:a", "pcm_s16le"]
        case "aiff": return ["-c:a", "pcm_s16be"]
        case "flac": return ["-c:a", "flac", "-compression_level", "8"]
        case "ogg": return ["-c:a", "libvorbis", "-q:a", "6"]
        case "opus": return ["-c:a", "libopus", "-b:a", "160k"]
        case "wma": return ["-c:a", "wmav2", "-b:a", "192k"]
        default: return []
        }
    }

    static func videoCodec(for format: String) -> [String] {
        // H.264 ve çoğu kodlayıcı çift piksel boyutu ister; tek sayılar bir piksel kırpılır.
        let even = ["-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2,setsar=1"]
        switch format {
        case "mp4", "mov":
            return even + ["-c:v", "libx264", "-preset", "medium", "-crf", "20", "-pix_fmt", "yuv420p",
                           "-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart"]
        case "mkv":
            return even + ["-c:v", "libx264", "-preset", "medium", "-crf", "20", "-pix_fmt", "yuv420p",
                           "-c:a", "aac", "-b:a", "192k"]
        case "webm":
            return even + ["-c:v", "libvpx-vp9", "-crf", "32", "-b:v", "0", "-row-mt", "1", "-pix_fmt", "yuv420p",
                           "-c:a", "libopus", "-b:a", "128k"]
        case "avi":
            return even + ["-c:v", "mpeg4", "-q:v", "3", "-c:a", "libmp3lame", "-q:a", "3"]
        case "wmv":
            return even + ["-c:v", "wmv2", "-q:v", "3", "-c:a", "wmav2", "-b:a", "192k"]
        default:
            return []
        }
    }

    /// ffmpeg'i özel bir geçici klasöre yazdırır, ilerlemeyi bildirir ve sonucu çakışmasız adla taşır.
    static func render(_ arguments: [String], input: URL, outputExtension: String, suffix: String,
                       duration: Double?, cancel: CancellationFlag, progress: ((Double?) -> Void)?) throws -> URL {
        let ffmpeg = try ToolLocator.require("ffmpeg")
        let planned = OutputNaming.freeURL(for: input, extension: outputExtension, suffix: suffix)
        let scratch = try OutputNaming.scratchFolder()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let staged = scratch.appendingPathComponent(planned.lastPathComponent)
        let parser = ProgressParser(duration: duration, report: progress)
        try ToolProcess.run(ffmpeg, ["-hide_banner", "-nostdin", "-v", "error", "-y"] + arguments
                                + ["-progress", "pipe:1", "-nostats", staged.path],
                            cancel: cancel, onOutput: { parser.feed($0) })
        try OutputNaming.checkOutputs([staged])
        progress?(1)
        return try OutputNaming.move(staged, into: planned.deletingLastPathComponent())
    }

    /// ffmpeg `-progress` çıktısındaki `out_time_us=` satırlarını orana çevirir.
    final class ProgressParser: @unchecked Sendable {
        private let duration: Double?
        private let report: ((Double?) -> Void)?
        private var pending = ""
        init(duration: Double?, report: ((Double?) -> Void)?) { self.duration = duration; self.report = report }
        func feed(_ data: Data) {
            guard let report else { return }
            pending += String(decoding: data, as: UTF8.self)
            let lines = pending.components(separatedBy: "\n")
            pending = lines.last ?? ""
            for line in lines.dropLast() where line.hasPrefix("out_time_us=") || line.hasPrefix("out_time_ms=") {
                guard let micro = Double(line.split(separator: "=").last ?? ""), let duration, duration > 0 else {
                    report(nil); continue
                }
                report(min(0.99, max(0, micro / 1_000_000 / duration)))
            }
        }
    }
}
