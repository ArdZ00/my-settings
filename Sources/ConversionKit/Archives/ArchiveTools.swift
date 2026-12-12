import Foundation

/// Arşiv açma ve arşiv biçimi değiştirme. macOS'taki `bsdtar` (libarchive) kullanılır:
/// ZIP, TAR, TAR.GZ/TGZ, RAR ve 7Z okunabilir. Mutlak yollar ve ".." içeren girdiler
/// libarchive tarafından reddedilir; her şey önce boş bir geçici klasöre açılır.
public enum ArchiveTools {
    public static let formats = ["zip", "tar", "gz", "rar"]

    public static func targets(for ext: String) -> [String] {
        switch normalized(ext) {
        case "zip": return ["tar", "gz"]
        case "tar": return ["zip", "gz"]
        case "gz": return ["zip", "tar"]
        case "rar": return ["zip", "tar", "gz"]
        default: return []
        }
    }

    static func normalized(_ ext: String) -> String {
        let e = ext.lowercased()
        return ["tgz", "gzip"].contains(e) ? "gz" : e
    }

    /// "Ad.tar.gz" → "Ad", "Ad.zip" → "Ad".
    static func baseName(_ input: URL) -> String {
        var url = input.deletingPathExtension()
        if ["gz", "gzip"].contains(input.pathExtension.lowercased()), url.pathExtension.lowercased() == "tar" {
            url = url.deletingPathExtension()
        }
        return url.lastPathComponent
    }

    /// Arşivi "<ad> Extracted" klasörüne açar.
    public static func extract(_ input: URL, cancel: CancellationFlag = CancellationFlag()) throws -> URL {
        let scratch = try OutputNaming.scratchFolder()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let name = baseName(input) + " Extracted"
        let staged = scratch.appendingPathComponent(name, isDirectory: true)
        try unpack(input, into: staged, cancel: cancel)
        return try OutputNaming.move(staged, into: input.deletingLastPathComponent())
    }

    /// Arşivi başka bir arşiv biçimine çevirir: zip, tar ya da gz (= .tar.gz).
    public static func convert(_ input: URL, to target: String, cancel: CancellationFlag = CancellationFlag()) throws -> URL {
        let target = normalized(target)
        guard targets(for: input.pathExtension).contains(target) else {
            throw ConversionError.notSupported("Arşiv yalnızca ZIP, TAR ya da GZIP'e çevrilebilir.")
        }
        let scratch = try OutputNaming.scratchFolder()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let contents = scratch.appendingPathComponent("contents", isDirectory: true)
        try unpack(input, into: contents, cancel: cancel)
        let base = baseName(input)
        let fileName = base + (target == "gz" ? ".tar.gz" : "." + target)
        let archive = scratch.appendingPathComponent(fileName)
        let items = try FileManager.default.contentsOfDirectory(atPath: contents.path).sorted()
        switch target {
        case "zip":
            try ToolProcess.run(URL(fileURLWithPath: "/usr/bin/bsdtar"),
                                ["-a", "-c", "-f", archive.path, "--format", "zip", "-C", contents.path] + items, cancel: cancel)
        case "tar":
            try ToolProcess.run(URL(fileURLWithPath: "/usr/bin/bsdtar"),
                                ["-c", "-f", archive.path, "-C", contents.path] + items, cancel: cancel)
        default:
            try ToolProcess.run(URL(fileURLWithPath: "/usr/bin/bsdtar"),
                                ["-c", "-z", "-f", archive.path, "-C", contents.path] + items, cancel: cancel)
        }
        try OutputNaming.checkOutputs([archive])
        let planned = input.deletingLastPathComponent().appendingPathComponent(fileName)
        if !OutputNaming.occupied(planned) {
            return try OutputNaming.move(archive, into: planned.deletingLastPathComponent())
        }
        // "Ad.tar.gz" alınmışsa "Ad 2.tar.gz" (çift uzantı korunur).
        var counter = 2
        while true {
            let name = base + " \(counter)" + (target == "gz" ? ".tar.gz" : "." + target)
            let candidate = planned.deletingLastPathComponent().appendingPathComponent(name)
            if !OutputNaming.occupied(candidate) {
                let renamed = scratch.appendingPathComponent(name)
                try FileManager.default.moveItem(at: archive, to: renamed)
                return try OutputNaming.move(renamed, into: planned.deletingLastPathComponent())
            }
            counter += 1
        }
    }

    /// Arşivi `folder` içine (oluşturarak) açar. Sıkıştırılmış tek bir dosya (.gz, tar değil) da açılabilir.
    static func unpack(_ input: URL, into folder: URL, cancel: CancellationFlag) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let bsdtar = URL(fileURLWithPath: "/usr/bin/bsdtar")
        do {
            // Önce içerik listesi: arşiv değilse burada hata verir.
            _ = try ToolProcess.run(bsdtar, ["-t", "-f", input.path], cancel: cancel)
            try ToolProcess.run(bsdtar, ["-x", "-f", input.path, "-C", folder.path, "--no-same-owner"], cancel: cancel)
        } catch ConversionError.cancelled {
            throw ConversionError.cancelled
        } catch {
            guard normalized(input.pathExtension) == "gz" else {
                throw ConversionError.badInput("\(input.lastPathComponent) açılamadı. Arşiv bozuk ya da parolalı olabilir.")
            }
            // Tar olmayan tek dosyalık gzip: içindeki dosyanın adı uzantısız addır.
            let output = folder.appendingPathComponent(input.deletingPathExtension().lastPathComponent)
            let result = try ToolProcess.run(URL(fileURLWithPath: "/usr/bin/gzip"), ["-d", "-c", input.path], cancel: cancel)
            try result.standardOutput.write(to: output)
        }
        let items = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        guard !items.isEmpty else { throw ConversionError.badInput("\(input.lastPathComponent) boş.") }
    }
}
