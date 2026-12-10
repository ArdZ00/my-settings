import SwiftUI
import MySettingsKit

struct ImageCompressView: View {
    @State var files: [URL]
    @StateObject private var runner = BatchRunner()
    @State private var quality = 0.75
    @State private var useTarget = false
    @State private var targetValue = 500.0
    @State private var targetUnit = 1024.0   // KB

    private var settings: CompressionSettings {
        CompressionSettings(quality: quality, targetBytes: useTarget ? Int64(targetValue * targetUnit) : nil)
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    LabeledContent("Kalite") {
                        HStack {
                            Slider(value: $quality, in: 0.05...1)
                            Text("%\(Int(quality * 100))").monospacedDigit().frame(width: 44, alignment: .trailing)
                        }
                    }
                    Toggle("Hedef dosya boyutu", isOn: $useTarget)
                    if useTarget {
                        LabeledContent("En fazla") {
                            HStack {
                                TextField("", value: $targetValue, format: .number.grouping(.never))
                                    .frame(width: 90).multilineTextAlignment(.trailing)
                                Picker("", selection: $targetUnit) {
                                    Text("KB").tag(1024.0)
                                    Text("MB").tag(1024.0 * 1024)
                                }
                                .labelsHidden().frame(width: 80)
                            }
                        }
                    }
                } footer: {
                    Text("JPG, WEBP ve HEIC kaliteyle küçülür. PNG kayıpsızdır: kalite etkisizdir, hedef boyut verilirse çözünürlük küçültülür. Sonuç \"– Compressed\" ekiyle orijinalin yanına kaydedilir.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .frame(height: useTarget ? 205 : 165)
            .disabled(runner.running)

            if files.isEmpty {
                DropPlaceholder(text: "JPG, PNG, WEBP veya HEIC görselleri buraya bırakın")
            } else {
                Table(files.map(Row.init)) {
                    TableColumn("Dosya") { Text($0.url.lastPathComponent) }
                    TableColumn("Önce") { row in Text(describe(ImageFiles.fileSize(row.url), ImageFiles.pixelSize(row.url))) }
                    TableColumn("Sonra") { row in
                        if let result = runner.results[row.url] {
                            Text(describe(result.newBytes, result.newSize))
                        } else if let error = runner.errors[row.url] {
                            Text(error).foregroundStyle(.red).help(error)
                        } else {
                            Text(runner.running ? "…" : "—").foregroundStyle(.secondary)
                        }
                    }
                    TableColumn("Kazanç") { row in
                        if let result = runner.results[row.url] {
                            let saved = Int((result.savedFraction * 100).rounded())
                            Text(saved >= 0 ? "%\(saved) küçüldü" : "değişmedi")
                                .foregroundStyle(saved > 0 ? .green : .secondary)
                        }
                    }
                    .width(110)
                }
            }

            Divider()
            HStack {
                Button("Görsel ekle…") { ToolLauncher.choose("Sıkıştırılacak görselleri seçin", images: true) { add($0) } }
                    .disabled(runner.running)
                if runner.running {
                    ProgressView(value: Double(runner.done), total: Double(max(1, runner.total))).frame(width: 160)
                    Text("\(runner.done)/\(runner.total)").monospacedDigit().foregroundStyle(.secondary)
                } else if !runner.results.isEmpty {
                    Text(summary).foregroundStyle(.secondary)
                }
                Spacer()
                if !runner.outputs.isEmpty, !runner.running {
                    Button("Finder'da göster") { NSWorkspace.shared.activateFileViewerSelecting(runner.outputs) }
                }
                if runner.running {
                    Button("İptal") { runner.cancel() }
                } else {
                    Button("Sıkıştır") { start() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(files.isEmpty)
                }
            }
            .padding(10)
        }
        .acceptsFileDrop(add)
    }

    private struct Row: Identifiable { let url: URL; var id: URL { url } }

    private var summary: String {
        let before = runner.results.values.reduce(0) { $0 + $1.originalBytes }
        let after = runner.results.values.reduce(0) { $0 + $1.newBytes }
        return "Toplam: \(bytes(before)) → \(bytes(after))"
    }

    private func describe(_ size: Int64, _ dims: (width: Int, height: Int)?) -> String {
        bytes(size) + (dims.map { " · \($0.width)×\($0.height)" } ?? "")
    }

    private func add(_ urls: [URL]) {
        let existing = Set(files)
        files += urls.filter { ImageFiles.isEditable($0) && !existing.contains($0) }
    }

    private func start() {
        let settings = self.settings
        runner.run(files) { url, token in try ImageCompressor.compress(url, settings: settings, token: token) }
    }
}
