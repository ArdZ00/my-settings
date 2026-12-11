import AppKit
import ConversionKit
import NashiCore

/// Dönüşüm işini yürütür (görseller: ConversionKit, diğerleri: henüz NashiCore); ilerlemeyi ve
/// hataları arayüze yayınlar. Aynı anda tek iş çalışır.
@MainActor final class Converter: ObservableObject {
    static let shared = Converter()

    @Published private(set) var working = false
    @Published private(set) var status = ""
    /// 0...1 arası; nil ise belirsiz ilerleme.
    @Published private(set) var progress: Double?

    private var token: CancellationToken?
    /// Yeni (ConversionKit) yoldaki işler için iptal işareti.
    private var flag: CancellationFlag?

    private init() {}

    /// Medya (ffmpeg) ve Office (LibreOffice) araçları uygulama içinden indirilir:
    /// ~/Library/Application Support/My Settings/Tools (Ayarlar ▸ Dönüştürme ▸ Bileşenler).
    var mediaToolsReady: Bool { DownloadableComponent.media.isAvailable }
    var officeToolsReady: Bool { DownloadableComponent.office.isAvailable }

    func formats(for inputs: [URL]) -> [String] { FeatureCatalog.formats(for: inputs) }

    /// Pencere açmadan, Nashi motorunda varsayılan ayarlarla çalışan araçların adları.
    /// Hangi dosyada görüneceklerini çark kayıt defteri (WheelToolRegistry) belirler.
    static let toolTitles: [ToolKind: String] = [
        .muteVideo: "Sesi kaldır",
        .extractArchive: "Arşivi aç",
        .createPDF: "PDF oluştur",
        .splitPDF: "PDF'i böl",
        .mergePDF: "PDF'leri birleştir",
    ]

    func convert(_ inputs: [URL], to format: String) {
        // Görsel → görsel/PDF: My Settings'in kendi motoru (ConversionKit).
        if inputs.allSatisfy({ ImageFormat(url: $0)?.conversionTargets.contains(format.lowercased()) == true }) {
            runImages(inputs, to: format.lowercased())
            return
        }
        run(inputs, operation: .convert(format), title: format.uppercased())
    }

    private func runImages(_ inputs: [URL], to format: String) {
        guard !working, !inputs.isEmpty else { return }
        let flag = CancellationFlag()
        self.flag = flag
        working = true
        progress = 0
        status = inputs.count == 1
            ? "\(inputs[0].lastPathComponent) → \(format.uppercased())"
            : "\(inputs.count) dosya → \(format.uppercased())"
        Task { [weak self] in
            var outputs: [URL] = []
            var failures: [String] = []
            for (index, input) in inputs.enumerated() {
                if flag.isRaised { break }
                let result = await Task.detached(priority: .userInitiated) {
                    try ImageConversion.convert(input, to: format, cancel: flag)
                }.result
                switch result {
                case .success(let url): outputs.append(url)
                case .failure(let error):
                    if !flag.isRaised { failures.append("\(input.lastPathComponent): \(error.localizedDescription)") }
                }
                self?.progress = Double(index + 1) / Double(inputs.count)
            }
            guard let self else { return }
            self.flag = nil
            if flag.isRaised {
                self.working = false; self.progress = nil; self.status = ""
            } else if failures.isEmpty {
                self.finish(outputs: outputs)
            } else {
                if !outputs.isEmpty, AppSettings.shared.revealOutputs { NSWorkspace.shared.activateFileViewerSelecting(outputs) }
                self.fail(ConversionError.failed(failures.joined(separator: "\n")), token: CancellationToken())
            }
        }
    }

    func runTool(_ inputs: [URL], kind: ToolKind) {
        run(inputs, operation: .tool(kind), title: Self.toolTitles[kind] ?? kind.title)
    }

    private func run(_ inputs: [URL], operation: NashiCore.Operation, title: String) {
        guard !working, !inputs.isEmpty else { return }
        let token = CancellationToken()
        self.token = token
        working = true
        progress = nil
        status = inputs.count == 1
            ? "\(inputs[0].lastPathComponent) → \(title)"
            : "\(inputs.count) dosya → \(title)"

        var options = OperationOptions()
        options.revealInFinder = false
        let request = ConversionRequest(inputs: inputs, operation: operation, options: options)

        Task { [weak self] in
            do {
                let outputs = try await Task.detached(priority: .userInitiated) {
                    try ConversionEngine.run(request, token: token) { value, _ in
                        Task { @MainActor in self?.receive(value, token: token) }
                    }
                }.value
                self?.finish(outputs: outputs)
            } catch {
                self?.fail(error, token: token)
            }
        }
    }

    func cancel() { token?.cancel(); flag?.raise() }

    private func receive(_ value: Double, token: CancellationToken) {
        guard working, self.token === token else { return }
        progress = value.isFinite && value >= 0 ? min(0.99, value) : nil
    }

    private func finish(outputs: [URL]) {
        working = false
        progress = nil
        status = ""
        NSSound(named: "Glass")?.play()
        if AppSettings.shared.revealOutputs, !outputs.isEmpty {
            NSWorkspace.shared.activateFileViewerSelecting(outputs)
        }
    }

    private func fail(_ error: Error, token: CancellationToken) {
        working = false
        progress = nil
        status = ""
        guard !token.isCancelled else { return }

        var message = error.localizedDescription
        if case NashiError.missingDependency = error {
            message += "\n\nBu dönüşüm için ek bileşen (ses/video için ffmpeg, Office için LibreOffice) gerekiyor. Ayarlar ▸ Dönüştürme ▸ Bileşenler bölümünden \"İndir\"e basarak kurabilirsiniz."
        }
        let alert = NSAlert()
        alert.messageText = "İşlem başarısız"
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Tamam")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
