import Foundation
import UniformTypeIdentifiers
import NashiCore

/// Markdown'ı HTML/PDF olarak dışa aktarır. Kaynak .md dosyasına dokunulmaz.
public enum MarkdownExport {
    static let maxImageBytes = 25_000_000

    /// Görece yerel görsel yolunu `folder` içindeki dosyaya çevirir (klasör dışına çıkamaz).
    public static func localImage(_ src: String, in folder: URL?) -> URL? {
        guard let folder, !src.isEmpty, URL(string: src)?.scheme == nil || src.hasPrefix("file:") else { return nil }
        let path = (src.removingPercentEncoding ?? src).components(separatedBy: "#")[0].components(separatedBy: "?")[0]
        let base = folder.resolvingSymlinksInPath().standardizedFileURL
        let file: URL
        if src.hasPrefix("file:") { guard let u = URL(string: src) else { return nil }; file = u }
        else if path.hasPrefix("/") { file = URL(fileURLWithPath: path) }
        else { file = base.appendingPathComponent(path) }
        let resolved = file.resolvingSymlinksInPath().standardizedFileURL
        guard resolved.path.hasPrefix(base.path + "/"),
              let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, (values.fileSize ?? .max) <= maxImageBytes,
              UTType(filenameExtension: resolved.pathExtension.lowercased())?.conforms(to: .image) == true else { return nil }
        return resolved
    }

    public static func dataURI(_ file: URL) -> String? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        let mime = UTType(filenameExtension: file.pathExtension.lowercased())?.preferredMIMEType ?? "image/png"
        return "data:\(mime);base64,\(data.base64EncodedString())"
    }

    /// Bağımsız HTML: yerel görseller dosyanın içine gömülür, böylece HTML tek başına taşınabilir.
    public static func html(_ markdown: String, title: String, baseFolder: URL?) -> String {
        MarkdownHTML.document(markdown, title: title) { src in
            localImage(src, in: baseFolder).flatMap(dataURI)
        }
    }

    /// PDF (A4, açık tema). Uzak görseller yüklenmez; yerel görseller geçici klasöre kopyalanıp kullanılır.
    public static func pdf(_ markdown: String, title: String, baseFolder: URL?, to output: URL, token: CancellationToken) throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("MySettings-md-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        var copied: [String: String] = [:]
        let html = MarkdownHTML.document(markdown, title: title, image: { src in
            if let name = copied[src] { return name }
            guard let file = localImage(src, in: baseFolder) else { return nil }
            let name = "img\(copied.count).\(file.pathExtension.lowercased())"
            guard (try? FileManager.default.copyItem(at: file, to: temp.appendingPathComponent(name))) != nil else { return nil }
            copied[src] = name
            return name
        }, forPrint: true)
        let page = temp.appendingPathComponent("index.html")
        try Data(html.utf8).write(to: page)
        // Önce geçici dosyaya yaz; başarılıysa hedefe taşı (yarım PDF kalmasın).
        let draft = temp.appendingPathComponent("out.pdf")
        try HTMLPDFExport.render(page, to: draft, token: token)
        if FileManager.default.fileExists(atPath: output.path) { _ = try FileManager.default.replaceItemAt(output, withItemAt: draft) }
        else { try FileManager.default.moveItem(at: draft, to: output) }
    }
}
