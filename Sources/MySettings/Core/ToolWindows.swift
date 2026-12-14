import AppKit
import UniformTypeIdentifiers
import SwiftUI
import ConversionKit
import MySettingsKit

/// Menü çubuğu uygulamasında araç pencerelerini açar. Aynı kimlikli pencere
/// yeniden açılırsa yeni içerikle öne getirilir.
@MainActor enum ToolWindows {
    private static var windows: [String: NSWindow] = [:]
    private static var closers: [String: CloseGuard] = [:]

    /// Pencere kapatılırken sorulacak soru (ör. kaydedilmemiş değişiklikler).
    final class CloseGuard: NSObject, NSWindowDelegate {
        let shouldClose: () -> Bool
        let onClose: () -> Void
        init(shouldClose: @escaping () -> Bool, onClose: @escaping () -> Void) { self.shouldClose = shouldClose; self.onClose = onClose }
        func windowShouldClose(_ sender: NSWindow) -> Bool { MainActor.assumeIsolated { shouldClose() } }
        func windowWillClose(_ notification: Notification) { MainActor.assumeIsolated { onClose() } }
    }

    static func window(_ id: String) -> NSWindow? { windows[id] }

    static func open<V: View>(id: String, title: String, size: NSSize, shouldClose: (() -> Bool)? = nil,
                              @ViewBuilder content: () -> V) {
        let window: NSWindow
        if let existing = windows[id] {
            window = existing
        } else {
            window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentMinSize = NSSize(width: min(size.width, 560), height: min(size.height, 380))
            window.center()
            windows[id] = window
        }
        window.title = title
        if let shouldClose {
            let guardian = CloseGuard(shouldClose: shouldClose) {
                // Kapanınca içerik (ve belge belleği) serbest kalsın.
                windows[id]?.contentView = nil
                windows[id] = nil
                closers[id] = nil
            }
            closers[id] = guardian
            window.delegate = guardian
        }
        window.contentView = NSHostingView(rootView: content())
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}

/// Araçları açan tek giriş noktası (çark, menü ve Finder "Birlikte Aç" buradan geçer).
@MainActor enum ToolLauncher {
    static func linkDownload() {
        ToolWindows.open(id: "link-download", title: "Bağlantıdan İndir", size: NSSize(width: 620, height: 520)) {
            LinkDownloadView()
        }
    }

    static func batchRename(_ files: [URL]) {
        ToolWindows.open(id: "rename", title: "Toplu Yeniden Adlandır", size: NSSize(width: 960, height: 600)) {
            BatchRenameView(files: files)
        }
    }

    static func compressImages(_ files: [URL]) {
        ToolWindows.open(id: "compress", title: "Görsel Sıkıştır", size: NSSize(width: 860, height: 560)) {
            ImageCompressView(files: files.filter(ImageFiles.isEditable))
        }
    }

    static func resizeImages(_ files: [URL]) {
        ToolWindows.open(id: "resize", title: "Görsel Boyutlandır", size: NSSize(width: 900, height: 580)) {
            ImageResizeView(files: files.filter(ImageFiles.isEditable))
        }
    }

    static func fileInfo(_ files: [URL]) {
        for file in files.prefix(5) {
            ToolWindows.open(id: "info-" + file.path, title: "Bilgi: \(file.lastPathComponent)", size: NSSize(width: 620, height: 640)) {
                FileInfoView(url: file)
            }
        }
    }

    /// PDF Merkezi. Şifreli dosyada şifre sorulur; kaynak dosya hiçbir zaman değiştirilmez.
    static func pdfCenter(_ url: URL, tool: PDFEditorModel.Tool = .select) {
        let id = "pdf-" + url.standardizedFileURL.path
        if let existing = ToolWindows.window(id), existing.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }
        var password: String?
        var copy: PDFWorkingCopy?
        while copy == nil {
            do {
                copy = try PDFWorkingCopy(url: url, password: password)
            } catch let error as PDFEditError where error == .passwordRequired || error == .wrongPassword {
                guard let entered = askPassword(for: url, wrong: error == .wrongPassword) else { return }
                password = entered
            } catch {
                NSApp.activate(ignoringOtherApps: true)
                let alert = NSAlert()
                alert.messageText = "\(url.lastPathComponent) açılamadı"
                alert.informativeText = error.localizedDescription
                alert.runModal()
                return
            }
        }
        let model = PDFEditorModel(copy: copy!)
        model.tool = tool
        ToolWindows.open(id: id, title: "PDF Merkezi — \(url.lastPathComponent)", size: NSSize(width: 1280, height: 820),
                         shouldClose: { model.confirmClose() }) {
            PDFEditorView(model: model)
        }
        ToolWindows.window(id)?.contentMinSize = NSSize(width: 900, height: 560)
    }

    /// Metin Araçları (OCR, temizleme, Markdown, QR, metinden görsel). Dosya verilirse işlenir.
    static func textTools(_ tab: TextToolsModel.Tab, files: [URL] = []) {
        let model = TextToolsModel.shared
        model.tab = tab
        ToolWindows.open(id: "text-tools", title: "Metin Araçları", size: NSSize(width: 1040, height: 700),
                         shouldClose: { model.confirmClose() }) {
            TextToolsView(model: model).environmentObject(AppSettings.shared)
        }
        ToolWindows.window("text-tools")?.contentMinSize = NSSize(width: 780, height: 540)
        if !files.isEmpty {
            switch tab {
            case .markdown: model.openMarkdown(files[0])
            case .ocr: model.extract(files)
            default: break
            }
        }
    }

    private static func askPassword(for url: URL, wrong: Bool) -> String? {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = wrong ? "Şifre yanlış" : "\(url.lastPathComponent) şifreli"
        alert.informativeText = "Düzenlemek için PDF'in şifresini girin. Şifre yalnızca bu dosyayı açmak için kullanılır, saklanmaz."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        alert.accessoryView = field
        alert.addButton(withTitle: "Aç")
        alert.addButton(withTitle: "Vazgeç")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn, !field.stringValue.isEmpty else { return nil }
        return field.stringValue
    }

    /// Önce dosya seçtirip aracı açar (menüden).
    static func choose(_ prompt: String, images: Bool = false, pdf: Bool = false, types: [UTType]? = nil, single: Bool = false,
                       then open: @escaping ([URL]) -> Void) {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = !single
        panel.canChooseDirectories = false
        panel.message = prompt
        panel.prompt = "Seç"
        if images { panel.allowedContentTypes = [.image] }
        if pdf { panel.allowedContentTypes = [.pdf] }
        if let types { panel.allowedContentTypes = types }
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        open(panel.urls)
    }

    static var exiftool: URL? {
        Bundle.main.resourceURL.map { $0.appendingPathComponent("Tools/ExifTool/exiftool") }
            .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }
}

// MARK: - Ortak parçalar

/// Dosya listesi üzerinde sırayla çalışan, iptal edilebilir iş (sıkıştırma, boyutlandırma).
@MainActor final class BatchRunner: ObservableObject {
    @Published private(set) var running = false
    @Published private(set) var done = 0
    @Published private(set) var total = 0
    @Published private(set) var results: [URL: ImageJobResult] = [:]
    @Published private(set) var errors: [URL: String] = [:]
    private var token: CancellationFlag?

    var outputs: [URL] { results.values.map(\.output) }

    func run(_ files: [URL], work: @escaping @Sendable (URL, CancellationFlag) throws -> ImageJobResult) {
        guard !running, !files.isEmpty else { return }
        let token = CancellationFlag()
        self.token = token
        running = true; done = 0; total = files.count; results = [:]; errors = [:]
        Task { @MainActor in
            for file in files {
                if token.isRaised { break }
                // Ağır iş arka planda; sonuçlar ana iş parçacığında yazılır.
                switch await Task.detached(priority: .userInitiated, operation: { try work(file, token) }).result {
                case .success(let result): results[file] = result
                case .failure(let error): if !token.isRaised { errors[file] = error.localizedDescription }
                }
                done += 1
            }
            running = false
            if !token.isRaised, !results.isEmpty {
                NSSound(named: "Glass")?.play()
                if AppSettings.shared.revealOutputs { NSWorkspace.shared.activateFileViewerSelecting(outputs) }
            }
        }
    }

    func cancel() { token?.raise() }
}

/// Pencereye dosya bırakmayı kabul eder.
struct FileDropModifier: ViewModifier {
    let accept: ([URL]) -> Void
    func body(content: Content) -> some View {
        content.onDrop(of: [.fileURL], isTargeted: nil) { providers in
            let group = DispatchGroup()
            var urls: [URL] = []
            let lock = NSLock()
            for provider in providers {
                group.enter()
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    if let url { lock.lock(); urls.append(url); lock.unlock() }
                    group.leave()
                }
            }
            group.notify(queue: .main) { if !urls.isEmpty { accept(urls) } }
            return true
        }
    }
}

extension View {
    func acceptsFileDrop(_ accept: @escaping ([URL]) -> Void) -> some View { modifier(FileDropModifier(accept: accept)) }
}

func bytes(_ value: Int64) -> String {
    let formatter = ByteCountFormatter()
    formatter.countStyle = .file
    formatter.allowsNonnumericFormatting = false // "Zero KB" yerine "0 KB"
    return formatter.string(fromByteCount: value)
}

/// Boş liste için ortak yer tutucu.
struct DropPlaceholder: View {
    let text: String
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "tray.and.arrow.down").font(.system(size: 34)).foregroundStyle(.secondary)
            Text(text).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
