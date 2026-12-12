import SwiftUI
import UniformTypeIdentifiers
import MySettingsKit

struct TextToolsView: View {
    @ObservedObject var model: TextToolsModel

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $model.tab) {
                ForEach(TextToolsModel.Tab.allCases) { tab in
                    Label(tab.title, systemImage: tab.symbol).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .padding(.vertical, 10)
            Divider()
            Group {
                switch model.tab {
                case .ocr: OCRTab(model: model)
                case .clean: CleanTab(model: model)
                case .markdown: MarkdownTab(model: model)
                case .qr: QRTab(model: model)
                case .image: TextImageTab(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 760, minHeight: 520)
        // ⌘1…⌘5 ile sekme değiştirme
        .background {
            ForEach(Array(TextToolsModel.Tab.allCases.enumerated()), id: \.offset) { n, tab in
                Button("") { model.tab = tab }.keyboardShortcut(KeyEquivalent(Character("\(n + 1)")), modifiers: .command).opacity(0)
            }
        }
    }
}

/// Alt bilgi/uyarı satırı.
struct NoteLine: View {
    let text: String?
    var isError = false
    var body: some View {
        if let text {
            Label(text, systemImage: isError ? "exclamationmark.triangle.fill" : "info.circle")
                .font(.callout)
                .foregroundStyle(isError ? Color.orange : Color.secondary)
                .lineLimit(2)
                .textSelection(.enabled)
        }
    }
}

// MARK: - Metin çıkar

struct OCRTab: View {
    @ObservedObject var model: TextToolsModel
    @EnvironmentObject private var settings: AppSettings
    @State private var targeted = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    ToolLauncher.choose("Metni çıkarılacak görselleri veya PDF'leri seçin", types: [.image, .pdf]) { model.extract($0) }
                } label: { Label("Dosya seç…", systemImage: "folder") }
                Button { model.extractFromScreen() } label: { Label("Ekrandan seç", systemImage: "rectangle.dashed") }
                    .help("Ekranda bir bölge seçin; metni tanınıp panoya kopyalanır.")
                Button { model.extractFromClipboard() } label: { Label("Panodaki görsel", systemImage: "doc.on.clipboard") }
                Spacer()
                Toggle("PDF'te metin katmanını yok say", isOn: $model.ocrForce)
                    .help("Açık: her sayfa görüntü olarak tanınır. Kapalı: metni seçilebilen sayfalar doğrudan okunur (daha hızlı ve kesin).")
                    .toggleStyle(.checkbox)
            }
            .disabled(model.ocrRunning)
            .padding(12)

            Divider()

            ZStack {
                TextEditor(text: $model.ocrText)
                    .font(.system(size: 13))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                if model.ocrText.isEmpty && !model.ocrRunning {
                    VStack(spacing: 8) {
                        Image(systemName: "text.viewfinder").font(.system(size: 38)).foregroundStyle(.secondary)
                        Text("Görsel veya PDF dosyalarını buraya bırakın").foregroundStyle(.secondary)
                        Text("Tanıma dilleri: \(languageNames). Tamamen bu Mac'te çalışır.").font(.caption).foregroundStyle(.tertiary)
                    }
                    .allowsHitTesting(false)
                }
                if model.ocrRunning {
                    VStack(spacing: 10) {
                        ProgressView(value: model.ocrProgress ?? 0).frame(width: 260)
                        Text(model.ocrStatus).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        Button("İptal") { model.cancelOCR() }.keyboardShortcut(.cancelAction)
                    }
                    .padding(20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .background(Color(nsColor: .textBackgroundColor))
            .overlay(RoundedRectangle(cornerRadius: 0).stroke(Color.accentColor, lineWidth: targeted ? 3 : 0))
            .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
                loadURLs(providers) { model.extract($0) }
                return true
            }

            if !model.ocrFailures.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(model.ocrFailures, id: \.self) { NoteLine(text: $0, isError: true) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 60)
                .padding(.horizontal, 12).padding(.top, 6)
            }

            Divider()
            HStack(spacing: 8) {
                NoteLine(text: model.ocrNote ?? (model.ocrFiles.isEmpty ? nil : "\(model.ocrFiles.count) dosya"))
                Spacer()
                let empty = model.ocrText.isEmpty || model.ocrRunning
                Button("Temizle sekmesine gönder") { model.sendToClean(model.ocrText) }.disabled(empty)
                Button { Clipboard.copy(model.ocrText); model.ocrNote = "Panoya kopyalandı." } label: { Label("Kopyala", systemImage: "doc.on.doc") }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                    .disabled(empty)
                Menu {
                    Button("Düz metin (.txt)…") { model.saveText(model.ocrText, name: baseName, markdown: false) }
                    Button("Markdown (.md)…") {
                        // Düzenlenmemişse sayfa başlıklı Markdown; kullanıcı düzenlediyse onun metni.
                        let md = model.ocrResult.flatMap { $0.plainText == model.ocrText ? $0.markdown : nil } ?? model.ocrText
                        model.saveText(md, name: baseName, markdown: true)
                    }
                } label: { Label("Kaydet", systemImage: "square.and.arrow.down") }
                    .fixedSize()
                    .disabled(empty)
            }
            .padding(12)
        }
    }

    private var baseName: String {
        model.ocrFiles.count == 1 ? model.ocrFiles[0].deletingPathExtension().lastPathComponent + " - Metin" : "Çıkarılan metin"
    }

    private var languageNames: String {
        settings.ocrLanguages.map { Locale(identifier: "tr_TR").localizedString(forIdentifier: $0) ?? $0 }.joined(separator: ", ")
    }
}

func loadURLs(_ providers: [NSItemProvider], then: @escaping ([URL]) -> Void) {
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
    group.notify(queue: .main) { if !urls.isEmpty { then(urls.sorted { $0.path < $1.path }) } }
}

// MARK: - Temizle

struct CleanTab: View {
    @ObservedObject var model: TextToolsModel
    @State private var note: String?

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                TextEditor(text: $model.cleanText)
                    .font(.system(size: 13))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(Color(nsColor: .textBackgroundColor))
                    .overlay {
                        if model.cleanText.isEmpty {
                            Text("Metni buraya yapıştırın veya yazın").foregroundStyle(.secondary).allowsHitTesting(false)
                        }
                    }
                Divider()
                HStack {
                    let s = TextCleaner.statistics(model.cleanText)
                    Text("\(s.words) kelime · \(s.characters) karakter (\(s.charactersWithoutSpaces) boşluksuz) · \(s.lines) satır · \(s.paragraphs) paragraf · ~\(s.readingMinutes) dk okuma")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    Spacer()
                    NoteLine(text: note)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
            }
            .frame(minWidth: 380)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Button { model.undoClean() } label: { Label("Geri al", systemImage: "arrow.uturn.backward") }
                            .keyboardShortcut("z", modifiers: [.command, .option])
                            .disabled(model.cleanHistory.isEmpty)
                            .help("Son temizleme işlemini geri alır (⌥⌘Z)")
                        Spacer()
                    }
                    ForEach(TextOperation.Group.allCases, id: \.self) { group in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(group.rawValue).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            ForEach(TextOperation.allCases.filter { $0.group == group }) { op in
                                Button { model.apply(op); note = nil } label: {
                                    Text(op.title).frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .disabled(model.cleanText.isEmpty)
                            }
                        }
                    }
                    Divider()
                    HStack {
                        Button("Yapıştır") { if let s = Clipboard.string { model.sendToClean(s) } }
                        Button("Kopyala") { Clipboard.copy(model.cleanText); note = "Panoya kopyalandı." }.disabled(model.cleanText.isEmpty)
                    }
                    Button("Kaydet (.txt)…") { model.saveText(model.cleanText, name: "Metin", markdown: false) }.disabled(model.cleanText.isEmpty)
                }
                .padding(14)
            }
            .frame(minWidth: 240, idealWidth: 260, maxWidth: 320)
        }
    }
}
