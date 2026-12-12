import Foundation

/// İsteğe bağlı olarak indirilen bileşenler. Sürümler sabittir; her indirme
/// yayımlanmış SHA-256 değeriyle doğrulanmadan kurulmaz.
public enum DownloadableComponent: String, CaseIterable, Sendable {
    /// ffmpeg + ffprobe (Apple Silicon)
    case media
    /// LibreOffice (Word, Excel, PowerPoint ↔ PDF)
    case office

    /// `componentsRoot` altındaki klasör. Önceki sürümlerin kurduğu klasörlerle aynı
    /// adlar korunur; böylece daha önce indirilen bileşenler yeniden indirilmez.
    public var folderName: String {
        switch self {
        case .media: return "media-v1"
        case .office: return "office-26.8.1"
        }
    }

    /// Bileşen hazır sayılması için bulunması gereken araçlar.
    public var tools: [String] {
        switch self {
        case .media: return ["ffmpeg", "ffprobe"]
        case .office: return ["soffice"]
        }
    }

    /// Araç bu uygulamanın klasöründe ya da sistemde (Homebrew, /Applications) bulunuyor mu?
    public var isAvailable: Bool { tools.allSatisfy { ToolLocator.find($0) != nil } }

    /// Bu uygulamanın kendi klasörüne indirilmiş mi?
    public var isInstalledHere: Bool { tools.allSatisfy { ToolLocator.installedComponent($0) != nil } }
}

enum ComponentCatalog {
    struct Package: Sendable {
        enum Form: Sendable {
            /// ZIP arşivi; içinde `tool` adlı tek çalıştırılabilir dosya var.
            case zippedExecutable(tool: String)
            /// DMG kalıbı; içinden `LibreOffice.app` kopyalanır.
            case diskImageApp(name: String)
        }
        let label: String
        /// Sırayla denenecek adresler (ilk başarılı olan kullanılır).
        let sources: [URL]
        let sha256: String
        let form: Form
    }

    static func relativePath(of tool: String) -> String? {
        switch tool {
        case "ffmpeg", "ffprobe": return "\(DownloadableComponent.media.folderName)/\(tool)"
        case "soffice": return "\(DownloadableComponent.office.folderName)/LibreOffice.app/Contents/MacOS/soffice"
        default: return nil
        }
    }

    /// İndirme üst sınırı: beklenmedik büyüklükte bir yanıt diske yazılmaz.
    static let sizeLimit: Int64 = 400 * 1024 * 1024

    static func packages(for component: DownloadableComponent) -> [Package] {
        switch component {
        case .media:
            // Apple tarafından onaylanmış (notarized) ffmpeg 9.1 arm64 yapıları.
            let base = "https://ffmpeg.martin-riedl.de/download/macos/arm64/1795207104_9.1/"
            return [
                Package(label: "ffmpeg", sources: [URL(string: base + "ffmpeg.zip")!],
                        sha256: "1f66e9a690a7f1c9e60b012379f8869c11818d1797f45b21dbb2f2564ba61ae1",
                        form: .zippedExecutable(tool: "ffmpeg")),
                Package(label: "ffprobe", sources: [URL(string: base + "ffprobe.zip")!],
                        sha256: "6ef2df5f575042923a28537ab37adf936f28bf3e7b85de23a1447ed447ec1dbd",
                        form: .zippedExecutable(tool: "ffprobe")),
            ]
        case .office:
            // The Document Foundation eski sürümleri "stable" klasöründen kaldırır;
            // arşiv adresi kalıcıdır. İki kaynak da aynı dosyayı (aynı SHA-256) sunar.
            return [
                Package(label: "LibreOffice 26.8.1", sources: [
                    URL(string: "https://downloadarchive.documentfoundation.org/libreoffice/old/26.8.1.1/mac/aarch64/LibreOffice_26.8.1.1_MacOS_aarch64.dmg")!,
                    URL(string: "https://download.documentfoundation.org/libreoffice/stable/26.8.1/mac/aarch64/LibreOffice_26.8.1_MacOS_aarch64.dmg")!,
                ], sha256: "ca074e0b13571efb30a31fc531c5f95e997030637325e5d5de92d67aefdf0dfc",
                   form: .diskImageApp(name: "LibreOffice.app")),
            ]
        }
    }
}
