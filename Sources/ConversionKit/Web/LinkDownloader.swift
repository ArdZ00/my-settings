import Foundation

/// Bir bağlantıdaki (YouTube ve yt-dlp'nin desteklediği diğer siteler) videoyu MP4,
/// ya da sesini MP3 olarak indirir. yt-dlp, ffmpeg ve deno kullanılır.
///
/// İndirme önce boş bir geçici klasöre yapılır; yalnızca tamamlanan dosyalar hedef
/// klasöre, var olan dosyaların üzerine yazılmadan taşınır.
public enum LinkDownloader {
    public enum Kind: String, CaseIterable, Sendable {
        case mp3, mp4
    }

    public enum VideoQuality: String, CaseIterable, Sendable {
        /// H.264 + AAC, en fazla 1080p: Mac, iPhone, Windows … her yerde oynar.
        case compatible1080
        case p720
        /// En yüksek çözünürlük (4K olabilir; VP9/AV1 kodlu olabilir).
        case best

        public var title: String {
            switch self {
            case .compatible1080: return "1080p (her yerde oynar)"
            case .p720: return "720p (daha küçük)"
            case .best: return "En yüksek (4K olabilir)"
            }
        }
    }

    public struct Options: Sendable {
        public var kind: Kind
        public var quality: VideoQuality = .compatible1080
        /// Bağlantı bir oynatma listesiyse tamamını indir (en fazla 200 öğe).
        public var wholePlaylist = false
        public init(kind: Kind, quality: VideoQuality = .compatible1080, wholePlaylist: Bool = false) {
            self.kind = kind; self.quality = quality; self.wholePlaylist = wholePlaylist
        }
    }

    /// İlerleme: (0…1 ya da belirsiz için nil, kullanıcıya gösterilecek kısa durum).
    public typealias Progress = @Sendable (Double?, String) -> Void

    /// Gerekli bileşenler (indirilebilir: ses/video + bağlantıdan indirme) hazır mı?
    public static var isReady: Bool { DownloadableComponent.web.isAvailable && DownloadableComponent.media.isAvailable }

    /// Metindeki ilk http(s) bağlantısını döndürür (ör. panodan yapıştırılan metin).
    public static func link(in text: String) -> URL? {
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let range = NSRange(text.startIndex..., in: text)
        for match in detector?.matches(in: text, range: range) ?? [] {
            if let url = match.url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") { return url }
        }
        return nil
    }

    /// yt-dlp'ye verilecek bağımsız değişkenler (test edilebilir olsun diye ayrı).
    static func arguments(for url: URL, options: Options, ffmpeg: URL, deno: URL, into folder: URL) -> [String] {
        var arguments = [
            "--ignore-config", "--no-cache-dir", "--newline", "--no-colors", "--no-mtime",
            "--ffmpeg-location", ffmpeg.deletingLastPathComponent().path,
            "--js-runtimes", "deno:\(deno.path)",
            // Ad: başlık (en fazla 180 bayt) — macOS'ta geçersiz karakterler yt-dlp tarafından değiştirilir.
            "-o", folder.appendingPathComponent("%(title).180B.%(ext)s").path,
            "--progress-template", "download:MSPROGRESS %(progress.downloaded_bytes)s %(progress.total_bytes)s %(progress.total_bytes_estimate)s",
            "--embed-metadata",
        ]
        arguments += options.wholePlaylist ? ["--yes-playlist", "--playlist-items", "1:200"]
                                           : ["--no-playlist", "--playlist-items", "1"]
        switch options.kind {
        case .mp3:
            arguments += ["-f", "bestaudio/best", "-x", "--audio-format", "mp3", "--audio-quality", "0",
                          "--embed-thumbnail"]
        case .mp4:
            switch options.quality {
            case .compatible1080:
                arguments += ["-f", "bv*[height<=1080]+ba/b[height<=1080]/bv*+ba/b",
                              "-S", "vcodec:h264,res,acodec:m4a"]
            case .p720:
                arguments += ["-f", "bv*[height<=720]+ba/b[height<=720]/bv*+ba/b",
                              "-S", "vcodec:h264,res,acodec:m4a"]
            case .best:
                arguments += ["-f", "bv*+ba/b", "-S", "res,fps,acodec:m4a"]
            }
            arguments += ["--merge-output-format", "mp4", "--remux-video", "mp4"]
        }
        arguments += ["--", url.absoluteString]
        return arguments
    }

    /// İndirir ve hedef klasöre taşınan dosyaları döndürür.
    public static func download(_ url: URL, options: Options, to destination: URL,
                                cancel: CancellationFlag = CancellationFlag(),
                                progress: Progress? = nil) throws -> [URL] {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            throw ConversionError.badInput("Geçerli bir bağlantı girin (https://… ile başlayan).")
        }
        guard DownloadableComponent.web.isAvailable else { throw ConversionError.toolMissing("Bağlantıdan indirme (yt-dlp)") }
        let ytdlp = try ToolLocator.require("yt-dlp")
        let deno = try ToolLocator.require("deno")
        let ffmpeg = try ToolLocator.require("ffmpeg")

        let scratch = try OutputNaming.scratchFolder()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let work = scratch.appendingPathComponent("files", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)

        let reader = OutputReader(kind: options.kind, report: progress)
        progress?(nil, "Bağlantı açılıyor…")
        do {
            try ToolProcess.run(ytdlp, arguments(for: url, options: options, ffmpeg: ffmpeg, deno: deno, into: work),
                                workingDirectory: scratch,
                                environment: ["HOME": scratch.path, "TMPDIR": scratch.path + "/"],
                                cancel: cancel, onOutput: { reader.feed($0) })
        } catch ConversionError.failed(let detail) {
            throw ConversionError.failed(explain(detail))
        }
        try cancel.throwIfCancelled()

        // Yarım kalan parçalar (.part, .ytdl, .temp) ve kapak görselleri taşınmaz.
        let finished = try FileManager.default.contentsOfDirectory(at: work, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == options.kind.rawValue }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !finished.isEmpty else { throw ConversionError.failed("İndirme tamamlanamadı; dosya oluşmadı.") }
        try OutputNaming.checkOutputs(finished)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        progress?(1, "Tamamlandı")
        return try finished.map { try OutputNaming.move($0, into: destination) }
    }

    /// yt-dlp hata metnini anlaşılır Türkçe açıklamaya çevirir.
    static func explain(_ detail: String) -> String {
        let line = detail.split(separator: "\n").last(where: { $0.contains("ERROR") }).map(String.init) ?? detail
        let message = line.replacingOccurrences(of: #"^.*?ERROR:\s*(\[[^\]]+\]\s*)?([\w-]+:\s*)?"#, with: "",
                                                options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = line.lowercased()
        let reason: String
        if lower.contains("private video") { reason = "Bu video gizli; indirilemez." }
        else if lower.contains("sign in to confirm your age") || lower.contains("age-restricted") { reason = "Video yaş kısıtlamalı; oturum açmadan indirilemez." }
        else if lower.contains("sign in to confirm") { reason = "Site indirmeyi engelledi (\"bot olmadığını doğrula\"). Biraz sonra yeniden deneyin." }
        else if lower.contains("unsupported url") { reason = "Bu bağlantı desteklenmiyor." }
        else if lower.contains("video unavailable") || lower.contains("not available") { reason = "Video kullanılamıyor (kaldırılmış ya da bölgenizde kapalı olabilir)." }
        else if lower.contains("members-only") || lower.contains("join this channel") { reason = "Yalnızca kanal üyelerine açık bir video." }
        else if lower.contains("live event") || lower.contains("is live") { reason = "Canlı yayın sürerken indirilemez." }
        else if lower.contains("unable to download") || lower.contains("timed out") || lower.contains("network") || lower.contains("resolve") { reason = "Bağlantı kurulamadı. İnternet bağlantınızı kontrol edin." }
        else if lower.contains("signature") || lower.contains("nsig") || lower.contains("http error 403") { reason = "Site yapısı değişmiş olabilir; yt-dlp'nin daha yeni bir sürümü gerekebilir." }
        else { reason = "İndirilemedi." }
        return message.isEmpty || reason == message ? reason : "\(reason)\n\nAyrıntı: \(message)"
    }

    /// yt-dlp çıktısından ilerleme ve aşama bilgisi çıkarır.
    final class OutputReader: @unchecked Sendable {
        private let kind: Kind
        private let report: Progress?
        private var pending = ""
        /// MP4'te görüntü ve ses ayrı indirilir; kaçıncı parçada olduğumuz.
        private var part = 0
        private var lastFraction = -1.0

        init(kind: Kind, report: Progress?) { self.kind = kind; self.report = report }

        func feed(_ data: Data) {
            guard let report else { return }
            pending += String(decoding: data, as: UTF8.self)
            let lines = pending.components(separatedBy: "\n")
            pending = lines.last ?? ""
            for line in lines.dropLast() { handle(line, report) }
        }

        private func handle(_ line: String, _ report: Progress) {
            if line.hasPrefix("MSPROGRESS ") {
                let values = line.split(separator: " ").dropFirst().map { Double($0) }
                guard let done = values.first ?? nil else { return }
                let total = (values.count > 1 ? values[1] : nil) ?? (values.count > 2 ? values[2] : nil)
                guard let total, total > 0 else { report(nil, "İndiriliyor…"); return }
                let fraction = min(1, done / total)
                if fraction + 0.05 < lastFraction { part += 1 }   // yeni parça başladı
                lastFraction = fraction
                let label = kind == .mp3 ? "Ses indiriliyor" : (part == 0 ? "Görüntü indiriliyor" : "Ses indiriliyor")
                let size = ByteCountFormatter.string(fromByteCount: Int64(total), countStyle: .file)
                // Toplam ilerlemenin %90'ı indirme, kalanı dönüştürme/birleştirme.
                let overall = kind == .mp3 ? fraction * 0.9 : (part == 0 ? fraction * 0.75 : 0.75 + fraction * 0.15)
                report(min(0.9, overall), "\(label): %\(Int(fraction * 100)) / \(size)")
            } else if line.hasPrefix("[ExtractAudio]") {
                report(0.92, "MP3'e dönüştürülüyor…")
            } else if line.hasPrefix("[Merger]") || line.hasPrefix("[VideoRemuxer]") {
                report(0.93, "Görüntü ve ses birleştiriliyor…")
            } else if line.hasPrefix("[EmbedThumbnail]") || line.hasPrefix("[Metadata]") {
                report(0.97, "Bilgiler ekleniyor…")
            } else if line.contains("Downloading playlist") || line.contains("Downloading item") {
                report(nil, line.replacingOccurrences(of: #"^\[[^\]]+\]\s*"#, with: "", options: .regularExpression))
            }
        }
    }
}
