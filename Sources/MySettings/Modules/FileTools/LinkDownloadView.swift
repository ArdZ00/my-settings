import AppKit
import ConversionKit
import SwiftUI

/// Bağlantıdan (YouTube …) MP3 ya da MP4 indirme penceresi.
@MainActor final class LinkDownloadModel: ObservableObject {
    @Published var link = ""
    @Published var kind: LinkDownloader.Kind = .mp3
    @Published var quality: LinkDownloader.VideoQuality = .compatible1080
    @Published var wholePlaylist = false
    @Published var destination: URL
    @Published private(set) var working = false
    @Published private(set) var progress: Double?
    @Published private(set) var message = ""
    @Published private(set) var results: [URL] = []
    @Published private(set) var error: String?
    private var flag: CancellationFlag?

    private static let destinationKey = "linkDownloadFolder"

    init() {
        let saved = UserDefaults.standard.string(forKey: Self.destinationKey).map { URL(fileURLWithPath: $0) }
        destination = saved ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        pasteFromClipboard()
    }

    var parsedLink: URL? { LinkDownloader.link(in: link) }

    func pasteFromClipboard() {
        guard let text = NSPasteboard.general.string(forType: .string), LinkDownloader.link(in: text) != nil else { return }
        link = LinkDownloader.link(in: text)!.absoluteString
    }

    func chooseDestination() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = destination
        panel.prompt = "Seç"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        destination = url
        UserDefaults.standard.set(url.path, forKey: Self.destinationKey)
    }

    func start() {
        guard !working, let url = parsedLink else { return }
        let options = LinkDownloader.Options(kind: kind, quality: quality, wholePlaylist: wholePlaylist)
        let destination = destination
        let flag = CancellationFlag()
        self.flag = flag
        working = true; error = nil; results = []; progress = nil; message = "Başlıyor…"
        Task { [weak self] in
            let report: LinkDownloader.Progress = { value, text in
                Task { @MainActor in
                    guard let self, self.flag === flag else { return }
                    self.progress = value; self.message = text
                }
            }
            let result = await Task.detached(priority: .userInitiated) {
                try LinkDownloader.download(url, options: options, to: destination, cancel: flag, progress: report)
            }.result
            guard let self else { return }
            self.flag = nil
            self.working = false
            self.progress = nil
            switch result {
            case .success(let files):
                self.results = files
                self.message = files.count == 1 ? "İndirildi: \(files[0].lastPathComponent)" : "\(files.count) dosya indirildi."
                NSSound(named: "Glass")?.play()
                if AppSettings.shared.revealOutputs { NSWorkspace.shared.activateFileViewerSelecting(files) }
            case .failure(let failure):
                self.message = ""
                if !flag.isRaised { self.error = failure.localizedDescription }
            }
        }
    }

    func cancel() {
        flag?.raise()
        message = "İptal edildi."
    }
}

struct LinkDownloadView: View {
    @StateObject private var model = LinkDownloadModel()
    @ObservedObject private var installer = ToolInstaller.shared

    private var missing: [ToolInstaller.Component] {
        [ToolInstaller.Component.web, .media].filter { !installer.isReady($0) }
    }

    var body: some View {
        Form {
            if !missing.isEmpty {
                Section {
                    ForEach(missing) { component in
                        LinkComponentRow(component: component)
                    }
                } header: {
                    Text("Önce gerekli bileşenleri indirin")
                }
            }
            Section {
                HStack {
                    TextField("Bağlantı", text: $model.link, prompt: Text("https://www.youtube.com/watch?v=…"))
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { model.start() }
                    Button("Yapıştır") { model.pasteFromClipboard() }
                }
                Picker("Biçim", selection: $model.kind) {
                    Text("MP3 (yalnızca ses)").tag(LinkDownloader.Kind.mp3)
                    Text("MP4 (video)").tag(LinkDownloader.Kind.mp4)
                }
                .pickerStyle(.segmented)
                if model.kind == .mp4 {
                    Picker("Kalite", selection: $model.quality) {
                        ForEach(LinkDownloader.VideoQuality.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                }
                Toggle("Oynatma listesiyse tamamını indir (en fazla 200)", isOn: $model.wholePlaylist)
                LabeledContent("Kaydedilecek yer") {
                    HStack {
                        Text(model.destination.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                            .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        Button("Değiştir…") { model.chooseDestination() }
                    }
                }
            } footer: {
                Text("Yalnızca indirme hakkınız olan içerikleri (kendi videolarınız, serbest lisanslı içerikler …) indirin.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                if model.working {
                    HStack {
                        if let progress = model.progress { ProgressView(value: progress) } else { ProgressView().controlSize(.small) }
                        Button("İptal") { model.cancel() }
                    }
                    Text(model.message).font(.caption).foregroundStyle(.secondary)
                } else {
                    HStack {
                        Button {
                            model.start()
                        } label: {
                            Label(model.kind == .mp3 ? "MP3 indir" : "MP4 indir", systemImage: "arrow.down.circle.fill")
                        }
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.parsedLink == nil || !missing.isEmpty)
                        if !model.results.isEmpty {
                            Button("Finder'da göster") { NSWorkspace.shared.activateFileViewerSelecting(model.results) }
                        }
                        Spacer()
                    }
                    if let error = model.error {
                        Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled)
                    } else if !model.message.isEmpty {
                        Text(model.message).font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 520)
    }
}

/// Eksik bileşen satırı: indirme düğmesi ve ilerleme.
private struct LinkComponentRow: View {
    let component: ToolInstaller.Component
    @ObservedObject private var installer = ToolInstaller.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(component.title)
                    Text(component.detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if case .working = installer.state(component) {
                    Button("İptal") { installer.cancel(component) }
                } else {
                    Button("İndir") { installer.install(component) }
                }
            }
            switch installer.state(component) {
            case .working(let progress, let message):
                if let progress { ProgressView(value: progress) } else { ProgressView().controlSize(.small) }
                Text(message).font(.caption).foregroundStyle(.secondary)
            case .failed(let message):
                Text("Kurulamadı: \(message)").font(.caption).foregroundStyle(.red)
            case .idle:
                EmptyView()
            }
        }
    }
}
