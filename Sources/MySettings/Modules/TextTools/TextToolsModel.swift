import AppKit
import SwiftUI
import UniformTypeIdentifiers
import NashiCore
import MySettingsKit

/// "Metin Araçları" penceresinin durumu. Pencere kapanıp açılsa da içerik korunur.
@MainActor final class TextToolsModel: ObservableObject {
    static let shared = TextToolsModel()

    enum Tab: String, CaseIterable, Identifiable {
        case ocr, clean, markdown, qr, image
        var id: String { rawValue }
        var title: String {
            switch self {
            case .ocr: return "Metin çıkar"
            case .clean: return "Temizle"
            case .markdown: return "Markdown"
            case .qr: return "QR kod"
            case .image: return "Metinden görsel"
            }
        }
        var symbol: String {
            switch self {
            case .ocr: return "text.viewfinder"
            case .clean: return "wand.and.stars"
            case .markdown: return "text.document"
            case .qr: return "qrcode"
            case .image: return "textformat"
            }
        }
    }

    @Published var tab: Tab = .ocr

    // MARK: Metin çıkar (OCR)

    @Published var ocrFiles: [URL] = []
    @Published var ocrForce = false
    @Published var ocrText = ""
    @Published var ocrResult: ExtractedText?
    @Published var ocrNote: String?
    @Published var ocrFailures: [String] = []
    @Published private(set) var ocrProgress: Double?
    @Published private(set) var ocrStatus = ""
    private var ocrToken: CancellationToken?

    var ocrRunning: Bool { ocrProgress != nil }

    func extract(_ files: [URL]) {
        let files = files.filter(TextExtractor.supports)
        guard !files.isEmpty else {
            ocrNote = "Görsel veya PDF seçin."
            return
        }
        ocrToken?.cancel()
        let token = CancellationToken()
        ocrToken = token
        ocrFiles = files
        ocrNote = nil
        ocrFailures = []
        ocrProgress = 0
        ocrStatus = "Hazırlanıyor…"
        let force = ocrForce, languages = AppSettings.shared.ocrLanguages
        Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try TextExtractor.extract(files, languages: languages, forceOCR: force, token: token) { value, status in
                    Task { @MainActor in
                        guard self.ocrToken === token else { return }
                        self.ocrProgress = value
                        if !status.isEmpty { self.ocrStatus = status }
                    }
                } }
            }.value
            guard ocrToken === token else { return }
            ocrProgress = nil
            ocrToken = nil
            switch result {
            case .success(let extracted):
                ocrResult = extracted
                ocrText = extracted.plainText
                ocrFailures = extracted.failures
                if extracted.isEmpty, extracted.failures.isEmpty { ocrNote = "Metin bulunamadı." }
                else {
                    let layer = extracted.sections.filter(\.fromTextLayer).count
                    ocrNote = layer > 0 ? "\(layer) PDF sayfası kendi metin katmanından okundu, diğerleri tanındı." : nil
                }
            case .failure(let error):
                if case PDFEditError.cancelled = error { ocrNote = "İptal edildi." }
                else { ocrNote = error.localizedDescription }
            }
        }
    }

    func cancelOCR() { ocrToken?.cancel(); ocrToken = nil; ocrProgress = nil; ocrNote = "İptal edildi." }

    /// Ekranın bir bölgesini seçtirir, metni tanır, panoya kopyalar.
    func extractFromScreen() {
        Task { @MainActor in
            guard let image = await ScreenCapture.selectArea() else { return }
            tab = .ocr
            ocrFiles = []
            ocrResult = nil
            ocrFailures = []
            ocrProgress = 0
            ocrStatus = "Ekran görüntüsü tanınıyor…"
            let languages = AppSettings.shared.ocrLanguages
            let result = await Task.detached(priority: .userInitiated) {
                Result { try TextExtractor.paragraphText(TextRecognizer.recognize(image, languages: languages)) }
            }.value
            ocrProgress = nil
            switch result {
            case .success(let text) where !text.isEmpty:
                ocrText = text
                Clipboard.copy(text)
                ocrNote = "Seçilen bölgedeki metin panoya kopyalandı."
            case .success:
                ocrText = ""
                ocrNote = "Seçilen bölgede metin bulunamadı."
            case .failure(let error):
                ocrNote = error.localizedDescription
            }
        }
    }

    func extractFromClipboard() {
        guard let image = Clipboard.image() else { ocrNote = "Panoda görsel yok."; return }
        tab = .ocr
        let languages = AppSettings.shared.ocrLanguages
        ocrProgress = 0
        ocrStatus = "Panodaki görsel tanınıyor…"
        Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try TextExtractor.paragraphText(TextRecognizer.recognize(image, languages: languages)) }
            }.value
            ocrProgress = nil
            ocrFiles = []
            ocrResult = nil
            switch result {
            case .success(let text): ocrText = text; ocrNote = text.isEmpty ? "Görselde metin bulunamadı." : nil
            case .failure(let error): ocrNote = error.localizedDescription
            }
        }
    }

    // MARK: Temizle

    @Published var cleanText = ""
    @Published private(set) var cleanHistory: [String] = []

    func apply(_ operation: TextOperation) {
        let result = operation.apply(cleanText)
        guard result != cleanText else { return }
        cleanHistory.append(cleanText)
        if cleanHistory.count > 50 { cleanHistory.removeFirst() }
        cleanText = result
    }

    func undoClean() {
        guard let last = cleanHistory.popLast() else { return }
        cleanText = last
    }

    func sendToClean(_ text: String) {
        cleanHistory.append(cleanText)
        cleanText = text
        tab = .clean
    }

    // MARK: Markdown

    @Published var markdown = "" { didSet { if markdown != oldValue { markdownDirty = markdown != savedMarkdown } } }
    @Published private(set) var markdownFile: URL?
    @Published private(set) var markdownDirty = false
    @Published private(set) var exporting = false
    @Published var markdownNote: String?
    private var savedMarkdown = ""
    private var fileDate: Date?
    private var exportToken: CancellationToken?

    var markdownTitle: String { markdownFile?.deletingPathExtension().lastPathComponent ?? "Adsız" }

    func openMarkdown(_ url: URL) {
        guard confirmDiscardMarkdown() else { return }
        do {
            let data = try Data(contentsOf: url)
            guard data.count < 20_000_000 else { throw PDFEditError.failed("Dosya çok büyük (20 MB üstü).") }
            let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
            savedMarkdown = text
            markdown = text
            markdownDirty = false
            markdownFile = url
            fileDate = modificationDate(url)
            markdownNote = nil
            tab = .markdown
        } catch {
            markdownNote = "\(url.lastPathComponent) açılamadı: \(error.localizedDescription)"
        }
    }

    func newMarkdown() {
        guard confirmDiscardMarkdown() else { return }
        savedMarkdown = ""; markdown = ""; markdownFile = nil; markdownDirty = false; markdownNote = nil
    }

    /// Açık dosyaya yazar (kullanıcı "Kaydet"e bastığında). Dosya başka yerde değiştiyse sorar.
    func saveMarkdown() {
        guard let url = markdownFile else { return saveMarkdownAs() }
        if let known = fileDate, let now = modificationDate(url), now > known.addingTimeInterval(0.5) {
            let alert = NSAlert()
            alert.messageText = "\(url.lastPathComponent) başka bir uygulamada değişmiş"
            alert.informativeText = "Kaydederseniz o değişiklikler kaybolur."
            alert.addButton(withTitle: "Yine de kaydet")
            alert.addButton(withTitle: "Farklı kaydet…")
            alert.addButton(withTitle: "Vazgeç")
            switch alert.runModal() {
            case .alertFirstButtonReturn: break
            case .alertSecondButtonReturn: return saveMarkdownAs()
            default: return
            }
        }
        write(to: url)
    }

    func saveMarkdownAs() {
        guard let url = SaveFile.ask(name: markdownTitle + ".md", type: UTType(filenameExtension: "md") ?? .plainText,
                                     directory: markdownFile?.deletingLastPathComponent()) else { return }
        write(to: url)
    }

    private func write(to url: URL) {
        do {
            try Data(markdown.utf8).write(to: url, options: .atomic)
            markdownFile = url
            savedMarkdown = markdown
            markdownDirty = false
            fileDate = modificationDate(url)
            markdownNote = "Kaydedildi: \(url.lastPathComponent)"
        } catch {
            markdownNote = "Kaydedilemedi: \(error.localizedDescription)"
        }
    }

    func exportHTML() {
        guard let url = SaveFile.ask(name: markdownTitle + ".html", type: .html, directory: markdownFile?.deletingLastPathComponent()) else { return }
        do {
            let html = MarkdownExport.html(markdown, title: markdownTitle, baseFolder: markdownFile?.deletingLastPathComponent())
            try Data(html.utf8).write(to: url, options: .atomic)
            markdownNote = "HTML kaydedildi: \(url.lastPathComponent)"
            revealIfWanted(url)
        } catch { markdownNote = "HTML kaydedilemedi: \(error.localizedDescription)" }
    }

    func exportPDF() {
        guard !exporting, let url = SaveFile.ask(name: markdownTitle + ".pdf", type: .pdf, directory: markdownFile?.deletingLastPathComponent()) else { return }
        let token = CancellationToken()
        exportToken = token
        exporting = true
        markdownNote = nil
        let text = markdown, title = markdownTitle, folder = markdownFile?.deletingLastPathComponent()
        Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try MarkdownExport.pdf(text, title: title, baseFolder: folder, to: url, token: token) }
            }.value
            exporting = false
            exportToken = nil
            switch result {
            case .success: markdownNote = "PDF kaydedildi: \(url.lastPathComponent)"; revealIfWanted(url)
            case .failure(let error):
                markdownNote = token.isCancelled ? "İptal edildi." : "PDF oluşturulamadı: \(error.localizedDescription)"
            }
        }
    }

    func cancelExport() { exportToken?.cancel() }

    /// Kaydedilmemiş Markdown varsa sorar. `true` = devam edilebilir.
    func confirmDiscardMarkdown() -> Bool {
        guard markdownDirty, !markdown.isEmpty else { return true }
        let alert = NSAlert()
        alert.messageText = "\(markdownTitle) kaydedilmedi"
        alert.informativeText = "Kaydetmezseniz Markdown'daki değişiklikler kaybolur."
        alert.addButton(withTitle: "Kaydet")
        alert.addButton(withTitle: "Kaydetme")
        alert.addButton(withTitle: "Vazgeç")
        switch alert.runModal() {
        case .alertFirstButtonReturn: saveMarkdown(); return !markdownDirty
        case .alertSecondButtonReturn: return true
        default: return false
        }
    }

    func confirmClose() -> Bool {
        if ocrRunning { cancelOCR() }
        if exporting { cancelExport() }
        guard confirmDiscardMarkdown() else { return false }
        // Pencere kapanınca kaydedilmemiş Markdown taslağı tutulmaz; diğer sekmeler korunur.
        if markdownDirty { savedMarkdown = ""; markdown = ""; markdownFile = nil; markdownDirty = false }
        return true
    }

    private func modificationDate(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    // MARK: QR

    enum QRKind: String, CaseIterable, Identifiable { case text = "Metin / bağlantı", wifi = "Wi-Fi"; var id: String { rawValue } }
    @Published var qrKind: QRKind = .text
    @Published var qrText = "https://"
    @Published var wifiName = ""
    @Published var wifiPassword = ""
    @Published var wifiHidden = false
    @Published var qrCorrection: QRCorrection = .medium
    @Published var qrModule = 12.0
    @Published var qrForeground = Color.black
    @Published var qrBackground = Color.white
    @Published var qrTransparent = false

    var qrPayload: String {
        switch qrKind {
        case .text: return qrText
        case .wifi: return wifiName.isEmpty ? "" : QRPayload.wifi(ssid: wifiName, password: wifiPassword, hidden: wifiHidden)
        }
    }

    func qrImage() -> Result<CGImage, Error> {
        Result {
            try QRGenerator.image(for: qrPayload, correction: qrCorrection, moduleSize: Int(qrModule.rounded()),
                                  foreground: qrForeground.rgba, background: qrTransparent ? .clear : qrBackground.rgba)
        }
    }

    // MARK: Metinden görsel

    @Published var imageText = "Merhaba!"
    @Published var imageStyle = TextImageStyle()
    @Published var imageColor = Color.black
    @Published var imageBackground = Color.white
    @Published var imageTransparent = false
    @Published var imageWrap = false
    @Published var imageWrapWidth = 600.0

    var effectiveImageStyle: TextImageStyle {
        var style = imageStyle
        style.color = imageColor.rgba
        style.background = imageTransparent ? nil : imageBackground.rgba
        style.maxWidth = imageWrap ? imageWrapWidth.rounded() : nil
        style.padding = style.padding.rounded()
        return style
    }

    // MARK: Ortak

    func saveImage(_ image: CGImage, name: String, dpi: Double = 72) {
        guard let url = SaveFile.ask(name: name + ".png", type: .png, directory: nil) else { return }
        do {
            try ImageFileWriter.write(image, to: url, type: .png, dpi: dpi)
            revealIfWanted(url)
        } catch {
            let alert = NSAlert()
            alert.messageText = "Görsel kaydedilemedi"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    func saveText(_ text: String, name: String, markdown: Bool) {
        let type: UTType = markdown ? (UTType(filenameExtension: "md") ?? .plainText) : .plainText
        guard let url = SaveFile.ask(name: name + (markdown ? ".md" : ".txt"), type: type, directory: nil) else { return }
        do {
            try Data(text.utf8).write(to: url, options: .atomic)
            revealIfWanted(url)
        } catch {
            let alert = NSAlert()
            alert.messageText = "Kaydedilemedi"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    private func revealIfWanted(_ url: URL) {
        if AppSettings.shared.revealOutputs { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }
}

extension Color {
    /// sRGB bileşenleri (dinamik renkler o anki görünüme göre çözülür).
    var rgba: RGBAColor {
        let ns = NSColor(self).usingColorSpace(.sRGB) ?? .black
        return RGBAColor(Double(ns.redComponent), Double(ns.greenComponent), Double(ns.blueComponent), Double(ns.alphaComponent))
    }
}

@MainActor enum SaveFile {
    /// Kaydetme paneli. Var olan dosyanın üzerine yazmayı macOS ayrıca onaylatır.
    static func ask(name: String, type: UTType, directory: URL?) -> URL? {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        if let directory { panel.directoryURL = directory }
        return panel.runModal() == .OK ? panel.url : nil
    }
}

enum Clipboard {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    static func copy(_ image: CGImage) {
        let pb = NSPasteboard.general
        pb.clearContents()
        let ns = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        if let png = ImageFileWriter.pngData(image) { pb.setData(png, forType: .png) }
        if let tiff = ns.tiffRepresentation { pb.setData(tiff, forType: .tiff) }
    }

    static func image() -> CGImage? {
        guard let ns = NSImage(pasteboard: NSPasteboard.general) else { return nil }
        var rect = NSRect(origin: .zero, size: ns.size)
        return ns.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    static var string: String? { NSPasteboard.general.string(forType: .string) }
}

/// Ekrandan bölge seçimi (macOS'un kendi `screencapture -i` arayüzü; Esc ile vazgeçilir).
@MainActor enum ScreenCapture {
    static func selectArea() async -> CGImage? {
        // Ekran Kaydı izni olmadan yalnızca masaüstü arka planı yakalanır.
        if !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "Ekran Kaydı izni gerekli"
            alert.informativeText = "Ekrandaki metni okuyabilmek için Sistem Ayarları ▸ Gizlilik ve Güvenlik ▸ Ekran ve Sistem Sesi Kaydı bölümünde My Settings'i açın. İzin verdikten sonra My Settings'in yeniden başlatılması gerekebilir. Görüntü yalnızca bu Mac'te işlenir ve saklanmaz."
            alert.addButton(withTitle: "Ayarları aç")
            alert.addButton(withTitle: "Vazgeç")
            if alert.runModal() == .alertFirstButtonReturn,
               let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                NSWorkspace.shared.open(url)
            }
            return nil
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("MySettings-ocr-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        let ok: Bool = await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = ["-i", "-x", file.path]
            process.terminationHandler = { _ in continuation.resume(returning: true) }
            do { try process.run() } catch { continuation.resume(returning: false) }
        }
        guard ok, FileManager.default.fileExists(atPath: file.path) else { return nil } // Esc
        return try? TextExtractor.orientedImage(file)
    }
}
