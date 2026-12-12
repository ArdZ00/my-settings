import Foundation

/// Çıktı dosyaları için çakışmasız adlar ve güvenli taşıma.
/// Var olan hiçbir dosyanın üzerine yazılmaz.
public enum OutputNaming {
    /// macOS'ta bir ad, ayrıştırılmış (NFD) biçimde en fazla 255 UTF-16 birimi olabilir.
    static let nameLimit = 255

    /// `girdi + ek + .uzantı` adında, klasörde henüz olmayan bir konum döndürür.
    /// Ad alınmışsa " 2", " 3" … eklenir. Ad çok uzunsa kök kısaltılır; ek ve uzantı korunur.
    public static func freeURL(for input: URL, extension ext: String, suffix: String = "",
                               in directory: URL? = nil) -> URL {
        let folder = directory ?? input.deletingLastPathComponent()
        let stem = input.deletingPathExtension().lastPathComponent
        let cleanExtension = ext.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        var counter = 1
        while true {
            let tail = suffix + (counter == 1 ? "" : " \(counter)")
            let name = fittedName(stem: stem, tail: tail, extension: cleanExtension)
            let candidate = folder.appendingPathComponent(name)
            if !occupied(candidate) { return candidate }
            counter += 1
        }
    }

    /// Bir adın (sembolik bağlantı dahil) kullanımda olup olmadığı. Bağlantı izlenmez:
    /// hedefi olmayan bir bağlantı da adı tutar.
    public static func occupied(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    /// `source` öğesini `directory` içine kendi adıyla (alınmışsa "Ad 2" …) taşır ve
    /// vardığı yeri döndürür. Ad seçimiyle taşıma arasında başka bir uygulama aynı adla
    /// dosya oluştursa bile o dosya ezilmez.
    @discardableResult
    public static func move(_ source: URL, into directory: URL) throws -> URL {
        var target = directory.appendingPathComponent(source.lastPathComponent)
        if occupied(target) { target = freeURL(for: source, extension: source.pathExtension, in: directory) }
        while true {
            let result = source.withUnsafeFileSystemRepresentation { from in
                target.withUnsafeFileSystemRepresentation { to in
                    renamex_np(from!, to!, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
                }
            }
            switch result {
            case 0:
                return target
            case EEXIST:
                target = freeURL(for: source, extension: source.pathExtension, in: directory)
            default:
                // Farklı birim (EXDEV) ya da RENAME_EXCL desteklemeyen dosya sistemi:
                // FileManager hedef varsa hata verir, yani yine üzerine yazmaz.
                try FileManager.default.moveItem(at: source, to: target)
                return target
            }
        }
    }

    /// İşlem başına ayrı, boş bir geçici klasör.
    public static func scratchFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("MySettings-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Her çıktının var olduğunu ve boş olmadığını doğrular.
    public static func checkOutputs(_ urls: [URL]) throws {
        guard !urls.isEmpty else { throw ConversionError.failed("İşlem hiçbir dosya üretmedi.") }
        for url in urls {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            guard let values else { throw ConversionError.failed("Çıktı bulunamadı: \(url.lastPathComponent)") }
            if values.isDirectory != true && (values.fileSize ?? 0) == 0 {
                throw ConversionError.failed("Boş bir çıktı oluştu: \(url.lastPathComponent)")
            }
        }
    }

    static func fittedName(stem: String, tail: String, extension ext: String) -> String {
        let ending = tail + (ext.isEmpty ? "" : "." + ext)
        func length(_ s: String) -> Int { s.decomposedStringWithCanonicalMapping.utf16.count }
        var root = stem
        // Karakter (grapheme) bazında kısaltılır; bir harf ile aksanı birbirinden ayrılmaz.
        while !root.isEmpty, length(root + ending) > nameLimit { root.removeLast() }
        return root + ending
    }
}
