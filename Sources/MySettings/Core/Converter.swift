import AppKit
import ConversionKit
import MySettingsKit

/// Dönüşüm ve dosya araçlarını yürütür; ilerlemeyi ve hataları arayüze yayınlar.
/// Aynı anda tek iş çalışır. İşler arka planda, dosya dosya yapılır; biri başarısız
/// olsa da diğerleri sürer ve sonunda hepsi tek uyarıda bildirilir.
@MainActor final class Converter: ObservableObject {
    static let shared = Converter()

    @Published private(set) var working = false
    @Published private(set) var status = ""
    /// 0...1 arası; nil ise belirsiz ilerleme.
    @Published private(set) var progress: Double?

    private var flag: CancellationFlag?

    private init() {}

    /// Medya (ffmpeg) ve Office (LibreOffice) araçları uygulama içinden indirilir:
    /// ~/Library/Application Support/My Settings/Tools (Ayarlar ▸ Dönüştürme ▸ Bileşenler).
    var mediaToolsReady: Bool { DownloadableComponent.media.isAvailable }
    var officeToolsReady: Bool { DownloadableComponent.office.isAvailable }

    func formats(for inputs: [URL]) -> [String] { ConversionCatalog.targets(for: inputs) }

    func convert(_ inputs: [URL], to format: String) {
        let format = format.lowercased()
        start(inputs, title: format.uppercased(), perFile: true) { input, flag, progress in
            try ConversionCatalog.convert(input, to: format, cancel: flag, progress: progress)
        }
    }

    func runTool(_ inputs: [URL], tool: FileTool) {
        // Birden çok girdiden tek çıktı üreten araçlar (PDF oluştur/birleştir) tek seferde çalışır.
        let together = tool == .createPDF || tool == .mergePDF
        if together {
            start([inputs[0]], title: tool.title, perFile: false, label: inputs.count) { _, flag, progress in
                try tool.run(inputs, cancel: flag, progress: progress)
            }
        } else {
            start(inputs, title: tool.title, perFile: true) { input, flag, progress in
                try tool.run([input], cancel: flag, progress: progress)
            }
        }
    }

    func cancel() { flag?.raise() }

    private func start(_ inputs: [URL], title: String, perFile: Bool, label: Int? = nil,
                       work: @escaping @Sendable (URL, CancellationFlag, @escaping @Sendable (Double?) -> Void) throws -> [URL]) {
        guard !working, !inputs.isEmpty else { return }
        let flag = CancellationFlag()
        self.flag = flag
        working = true
        progress = nil
        let count = label ?? inputs.count
        status = count == 1 ? "\(inputs[0].lastPathComponent) → \(title)" : "\(count) dosya → \(title)"

        Task { [weak self] in
            var outputs: [URL] = []
            var failures: [String] = []
            for (index, input) in inputs.enumerated() {
                if flag.isRaised { break }
                let total = Double(inputs.count)
                let report: @Sendable (Double?) -> Void = { value in
                    Task { @MainActor in
                        guard let self, self.flag === flag else { return }
                        self.progress = value.map { min(0.99, (Double(index) + max(0, min(1, $0))) / total) }
                    }
                }
                let result = await Task.detached(priority: .userInitiated) { try work(input, flag, report) }.result
                switch result {
                case .success(let urls): outputs += urls
                case .failure(let error):
                    guard !flag.isRaised else { break }
                    failures.append(perFile && inputs.count > 1
                                    ? "\(input.lastPathComponent): \(error.localizedDescription)"
                                    : error.localizedDescription)
                }
            }
            guard let self else { return }
            self.flag = nil
            self.working = false
            self.progress = nil
            self.status = ""
            if flag.isRaised { return }
            if !outputs.isEmpty, AppSettings.shared.revealOutputs {
                NSWorkspace.shared.activateFileViewerSelecting(outputs)
            }
            if failures.isEmpty {
                NSSound(named: "Glass")?.play()
            } else {
                self.showFailure(failures.joined(separator: "\n"),
                                 partial: outputs.isEmpty ? nil : outputs.count)
            }
        }
    }

    private func showFailure(_ message: String, partial: Int?) {
        let alert = NSAlert()
        alert.messageText = partial == nil ? "İşlem başarısız" : "Bazı dosyalar işlenemedi"
        alert.informativeText = message + (partial.map { "\n\nTamamlanan çıktı sayısı: \($0)." } ?? "")
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Tamam")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
