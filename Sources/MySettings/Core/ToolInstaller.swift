import AppKit
import ConversionKit

/// Ses/video (ffmpeg), Office (LibreOffice) ve bağlantıdan indirme (yt-dlp) bileşenlerini My Settings'in kendi klasörüne kurar.
/// İndirme yalnızca kullanıcı istediğinde yapılır; sürümler sabittir ve SHA-256 ile doğrulanır.
@MainActor final class ToolInstaller: ObservableObject {
    static let shared = ToolInstaller()

    enum Component: String, CaseIterable, Identifiable {
        case media, office, web
        var id: String { rawValue }
        var title: String {
            switch self {
            case .media: return "Ses ve video (ffmpeg)"
            case .office: return "Office belgeleri (LibreOffice)"
            case .web: return "Bağlantıdan indirme (yt-dlp)"
            }
        }
        var detail: String {
            switch self {
            case .media: return "MP3, MP4, MOV, GIF … dönüştürme ve videonun sesini kaldırma. Yaklaşık 150 MB."
            case .office: return "Word, Excel, PowerPoint, Pages ↔ PDF dönüştürme. Yaklaşık 400 MB indirme, 800 MB disk."
            case .web: return "YouTube ve benzeri bağlantılardan MP3/MP4 indirme (yt-dlp + deno). Yaklaşık 80 MB; ses/video bileşeni de gerekir."
            }
        }
        var component: DownloadableComponent {
            switch self {
            case .media: return .media
            case .office: return .office
            case .web: return .web
            }
        }
        /// Kurulu klasör adı.
        var folder: String { component.folderName }
    }

    enum State: Equatable {
        case idle
        case working(progress: Double?, message: String)
        case failed(String)
    }

    @Published private(set) var states: [Component: State] = [:]
    @Published private(set) var refresh = 0
    private var tokens: [Component: CancellationFlag] = [:]

    var root: URL { ToolLocator.componentsRoot }

    func isReady(_ c: Component) -> Bool {
        _ = refresh
        return c.component.isAvailable
    }

    /// Bileşen bu uygulamanın klasöründe mi, yoksa sistemde (Homebrew, /Applications) mi bulundu?
    func isInstalledHere(_ c: Component) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent(c.folder).path)
    }

    func state(_ c: Component) -> State { states[c] ?? .idle }

    func install(_ c: Component) {
        guard tokens[c] == nil else { return }
        let token = CancellationFlag()
        tokens[c] = token
        states[c] = .working(progress: 0, message: "Başlıyor…")
        Task { @MainActor in
            do {
                let progress: @Sendable (Double?, String) -> Void = { value, message in
                    Task { @MainActor in
                        guard ToolInstaller.shared.tokens[c] != nil else { return }
                        ToolInstaller.shared.states[c] = .working(progress: value, message: message)
                    }
                }
                try await ComponentInstaller.install(c.component, cancel: token, progress: progress)
                states[c] = .idle
                NSSound(named: "Glass")?.play()
            } catch {
                states[c] = token.isRaised ? .idle : .failed(error.localizedDescription)
            }
            tokens[c] = nil
            refresh += 1
        }
    }

    func cancel(_ c: Component) {
        tokens[c]?.raise()
        tokens[c] = nil
        states[c] = .idle
    }

    /// Bileşeni Çöp Sepeti'ne taşır (yalnızca bu uygulamanın klasöründekini).
    func remove(_ c: Component) {
        let alert = NSAlert()
        alert.messageText = "\(c.title) kaldırılsın mı?"
        alert.informativeText = "Bileşen Çöp Sepeti'ne taşınır. Gerektiğinde yeniden indirebilirsiniz."
        alert.addButton(withTitle: "Kaldır")
        alert.addButton(withTitle: "Vazgeç")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let url = root.appendingPathComponent(c.folder)
        do { try FileManager.default.trashItem(at: url, resultingItemURL: nil) }
        catch { states[c] = .failed(error.localizedDescription) }
        refresh += 1
    }
}
