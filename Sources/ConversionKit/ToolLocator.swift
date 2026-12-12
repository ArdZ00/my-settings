import Foundation

/// Harici araçların (ffmpeg, ffprobe, LibreOffice, exiftool) yerini bulur.
///
/// Arama sırası:
/// 1. `MYSETTINGS_<AD>` ortam değişkeni (testler ve geliştirme için)
/// 2. Uygulama paketindeki `Contents/Resources/Tools`
/// 3. Uygulamanın indirdiği bileşenler (`~/Library/Application Support/My Settings/Tools`)
/// 4. Homebrew ve sistem yolları, `/Applications/LibreOffice.app`
public enum ToolLocator {
    /// İndirilen bileşenlerin kök klasörü.
    public static var componentsRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("My Settings/Tools", isDirectory: true)
    }

    /// Aracı bulamazsa `ConversionError.toolMissing` fırlatır.
    public static func require(_ name: String) throws -> URL {
        guard let url = find(name) else { throw ConversionError.toolMissing(name) }
        return url
    }

    public static func find(_ name: String) -> URL? {
        candidates(for: name).first(where: isRunnable)
    }

    /// Yalnızca bu uygulamanın indirdiği kopyaya bakar (kurulum durumu için).
    public static func installedComponent(_ name: String) -> URL? {
        guard let relative = ComponentCatalog.relativePath(of: name) else { return nil }
        let url = componentsRoot.appendingPathComponent(relative)
        return isRunnable(url) ? url : nil
    }

    static func candidates(for name: String) -> [URL] {
        var paths: [String] = []
        if let override = ProcessInfo.processInfo.environment["MYSETTINGS_" + name.uppercased()] {
            paths.append(override)
        }
        if let resources = Bundle.main.resourceURL?.appendingPathComponent("Tools") {
            switch name {
            case "exiftool": paths.append(resources.appendingPathComponent("ExifTool/exiftool").path)
            case "soffice": paths.append(resources.appendingPathComponent("LibreOffice.app/Contents/MacOS/soffice").path)
            default: break
            }
            paths.append(resources.appendingPathComponent(name).path)
        }
        if let relative = ComponentCatalog.relativePath(of: name) {
            paths.append(componentsRoot.appendingPathComponent(relative).path)
        }
        #if DEBUG
        // swift test / swift run: kaynak ağacındaki Resources/Tools.
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        if name == "exiftool" { paths.append(repository.appendingPathComponent("Resources/Tools/ExifTool/exiftool").path) }
        #endif
        paths += ["/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)", "/usr/bin/\(name)"]
        if name == "soffice" { paths.append("/Applications/LibreOffice.app/Contents/MacOS/soffice") }
        return paths.map { URL(fileURLWithPath: $0) }
    }

    /// Çalıştırılabilir, boş olmayan, sıradan bir dosya mı? Klasörler de "çalıştırılabilir"
    /// izni taşır (ör. ExifTool klasörü ile exiftool betiği), bu yüzden dosya türü de denetlenir.
    static func isRunnable(_ url: URL) -> Bool {
        let real = url.resolvingSymlinksInPath()
        guard let values = try? real.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, (values.fileSize ?? 0) > 0 else { return false }
        return FileManager.default.isExecutableFile(atPath: real.path)
    }
}
