import AppKit
import NashiCore

/// Ses/video (ffmpeg) ve Office (LibreOffice) bileşenlerini My Settings'in kendi klasörüne kurar.
/// İndirme yalnızca kullanıcı istediğinde yapılır; sürümler sabittir ve SHA-256 ile doğrulanır.
@MainActor final class ToolInstaller: ObservableObject {
    static let shared = ToolInstaller()

    enum Component: String, CaseIterable, Identifiable {
        case media, office
        var id: String { rawValue }
        var title: String { self == .media ? "Ses ve video (ffmpeg)" : "Office belgeleri (LibreOffice)" }
        var detail: String {
            self == .media
                ? "MP3, MP4, MOV, GIF … dönüştürme ve videonun sesini kaldırma. Yaklaşık 150 MB."
                : "Word, Excel, PowerPoint, Pages ↔ PDF dönüştürme. Yaklaşık 400 MB indirme, 800 MB disk."
        }
        /// Kurulu klasör adı (NashiCore ile aynı).
        var folder: String { self == .media ? "media-v1" : "office-26.8.1" }
    }

    enum State: Equatable {
        case idle
        case working(progress: Double?, message: String)
        case failed(String)
    }

    @Published private(set) var states: [Component: State] = [:]
    @Published private(set) var refresh = 0
    private var tokens: [Component: CancellationToken] = [:]

    var root: URL { ExternalToolSetup.root }

    func isReady(_ c: Component) -> Bool {
        _ = refresh
        return c == .media ? ExternalToolSetup.mediaReady : ExternalToolSetup.officeReady
    }

    /// Bileşen bu uygulamanın klasöründe mi, yoksa sistemde (Homebrew, /Applications) mi bulundu?
    func isInstalledHere(_ c: Component) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent(c.folder).path)
    }

    func state(_ c: Component) -> State { states[c] ?? .idle }

    func install(_ c: Component) {
        guard tokens[c] == nil else { return }
        let token = CancellationToken()
        tokens[c] = token
        states[c] = .working(progress: 0, message: "Başlıyor…")
        Task { @MainActor in
            do {
                let progress: @Sendable (Double?, String) -> Void = { value, message in
                    Task { @MainActor in
                        guard ToolInstaller.shared.tokens[c] != nil else { return }
                        ToolInstaller.shared.states[c] = .working(progress: value, message: Self.translate(message))
                    }
                }
                if c == .media {
                    try await ExternalToolSetup.installMedia(token: token, progress: progress)
                } else {
                    try await ExternalToolSetup.installOffice(token: token, progress: progress)
                }
                states[c] = .idle
                NSSound(named: "Glass")?.play()
            } catch {
                states[c] = token.isCancelled ? .idle : .failed(error.localizedDescription)
            }
            tokens[c] = nil
            refresh += 1
        }
    }

    func cancel(_ c: Component) {
        tokens[c]?.cancel()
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

    private nonisolated static func translate(_ message: String) -> String {
        if message.hasPrefix("Downloading ") {
            return "İndiriliyor: " + message.dropFirst("Downloading ".count).replacingOccurrences(of: "…", with: "") + "…"
        }
        if message.contains("Verifying") { return "Doğrulanıyor ve hazırlanıyor…" }
        if message.contains("ready") { return "Hazır" }
        return message
    }
}
