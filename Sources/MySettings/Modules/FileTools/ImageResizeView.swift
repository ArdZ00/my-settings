import SwiftUI
import MySettingsKit

struct ImageResizeView: View {
    @State var files: [URL]
    @StateObject private var runner = BatchRunner()
    @State private var settings = ResizeSettings()
    @State private var preset = ResizePreset.all[1].name

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Picker("Ölçü", selection: $settings.mode) {
                        Text("Piksel").tag(ResizeSettings.Mode.dimensions)
                        Text("Yüzde").tag(ResizeSettings.Mode.percent)
                    }
                    .pickerStyle(.segmented)

                    if settings.mode == .dimensions {
                        Picker("Hazır profil", selection: $preset) {
                            Text("Özel").tag("")
                            ForEach(ResizePreset.all) { Text($0.name).tag($0.name) }
                        }
                        .onChange(of: preset) { _, name in
                            guard let p = ResizePreset.all.first(where: { $0.name == name }) else { return }
                            settings.width = p.width; settings.height = p.height
                        }
                        LabeledContent("Genişlik × Yükseklik") {
                            HStack {
                                TextField("oto", value: $settings.width, format: .number.grouping(.never))
                                    .frame(width: 80).multilineTextAlignment(.trailing)
                                Text("×")
                                TextField("oto", value: $settings.height, format: .number.grouping(.never))
                                    .frame(width: 80).multilineTextAlignment(.trailing)
                                Text("px").foregroundStyle(.secondary)
                            }
                        }
                        Toggle("En-boy oranını koru (kutuya sığdır)", isOn: $settings.keepAspectRatio)
                    } else {
                        LabeledContent("Ölçek") {
                            HStack {
                                Slider(value: $settings.percent, in: 5...200, step: 5)
                                Text("%\(Int(settings.percent))").monospacedDigit().frame(width: 48, alignment: .trailing)
                            }
                        }
                    }
                    Toggle("Küçük görselleri büyüt", isOn: $settings.allowUpscale)
                    Picker("Çıktı biçimi", selection: $settings.outputFormat) {
                        Text("Özgün biçim").tag(String?.none)
                        ForEach(ImageResizer.outputFormats, id: \.self) { Text($0.uppercased()).tag(Optional($0)) }
                    }
                } footer: {
                    Text("Bir kenarı boş bırakırsanız orandan hesaplanır. Sonuç, yeni boyut eklenmiş adla orijinalin yanına kaydedilir (ör. \"foto - 1920x1080.jpg\"). Meta veriler korunur.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .frame(height: 330)
            .disabled(runner.running)
            .onChange(of: settings.width) { _, _ in syncPreset() }
            .onChange(of: settings.height) { _, _ in syncPreset() }

            if files.isEmpty {
                DropPlaceholder(text: "Boyutlandırılacak görselleri buraya bırakın")
            } else {
                Table(files.map(Row.init)) {
                    TableColumn("Dosya") { Text($0.url.lastPathComponent) }
                    TableColumn("Özgün") { row in
                        Text(ImageFiles.pixelSize(row.url).map { "\($0.width)×\($0.height)" } ?? "?")
                    }
                    .width(110)
                    TableColumn("Yeni") { row in
                        if let size = ImageFiles.pixelSize(row.url) {
                            let t = ImageResizer.targetSize(original: size.width, size.height, settings: settings)
                            Text("\(t.width)×\(t.height)").fontWeight(.semibold)
                        }
                    }
                    .width(110)
                    TableColumn("Sonuç") { row in
                        if let result = runner.results[row.url] {
                            Text("\(result.output.lastPathComponent) · \(bytes(result.newBytes))")
                        } else if let error = runner.errors[row.url] {
                            Text(error).foregroundStyle(.red).help(error)
                        } else {
                            Text(runner.running ? "…" : "—").foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Divider()
            HStack {
                Button("Görsel ekle…") { ToolLauncher.choose("Boyutlandırılacak görselleri seçin", images: true) { add($0) } }
                    .disabled(runner.running)
                if runner.running {
                    ProgressView(value: Double(runner.done), total: Double(max(1, runner.total))).frame(width: 160)
                    Text("\(runner.done)/\(runner.total)").monospacedDigit().foregroundStyle(.secondary)
                }
                Spacer()
                if !runner.outputs.isEmpty, !runner.running {
                    Button("Finder'da göster") { NSWorkspace.shared.activateFileViewerSelecting(runner.outputs) }
                }
                if runner.running {
                    Button("İptal") { runner.cancel() }
                } else {
                    Button("Boyutlandır") { start() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(files.isEmpty || (settings.mode == .dimensions && settings.width == nil && settings.height == nil))
                }
            }
            .padding(10)
        }
        .acceptsFileDrop(add)
    }

    private struct Row: Identifiable { let url: URL; var id: URL { url } }

    private func syncPreset() {
        let match = ResizePreset.all.first { $0.width == settings.width && $0.height == settings.height }
        if preset != (match?.name ?? "") { preset = match?.name ?? "" }
    }

    private func add(_ urls: [URL]) {
        let existing = Set(files)
        files += urls.filter { ImageFiles.isEditable($0) && !existing.contains($0) }
    }

    private func start() {
        let settings = self.settings
        runner.run(files) { url, token in try ImageResizer.resize(url, settings: settings, token: token) }
    }
}
