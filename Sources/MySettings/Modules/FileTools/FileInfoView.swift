import SwiftUI
import MySettingsKit

struct FileInfoView: View {
    let url: URL
    @State private var report: FileReport?
    @State private var search = ""
    @State private var showAllMetadata = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable().frame(width: 48, height: 48)
                VStack(alignment: .leading) {
                    Text(url.lastPathComponent).font(.headline).textSelection(.enabled)
                    Text(url.deletingLastPathComponent().path).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
            }
            .padding(14)
            Divider()

            if let report {
                Form {
                    ForEach(report.sections) { section in
                        Section(section.title) {
                            ForEach(section.rows) { row in
                                LabeledContent(row.key) { Text(row.value).textSelection(.enabled).multilineTextAlignment(.trailing) }
                            }
                        }
                    }
                    Section {
                        if let error = report.metadataError {
                            Text(error).foregroundStyle(.red)
                        } else if report.metadata.isEmpty {
                            Text("Meta veri bulunamadı.").foregroundStyle(.secondary)
                        } else {
                            DisclosureGroup("Tüm etiketler (\(report.metadata.count))", isExpanded: $showAllMetadata) {
                                TextField("Ara", text: $search)
                                ForEach(filtered(report.metadata)) { row in
                                    LabeledContent(row.key) { Text(row.value).textSelection(.enabled).lineLimit(3) }
                                        .font(.callout)
                                }
                            }
                        }
                    } header: {
                        Text("Meta veriler (ExifTool)")
                    }
                }
                .formStyle(.grouped)
            } else {
                ProgressView("Okunuyor…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Divider()
            HStack {
                Button("Bilgileri kopyala") { copy() }.disabled(report == nil)
                Spacer()
                Button("Finder'da göster") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            .padding(10)
        }
        .task(id: url) { report = await FileInspector.inspect(url, exiftool: ToolLauncher.exiftool) }
    }

    private func filtered(_ rows: [InfoRow]) -> [InfoRow] {
        search.isEmpty ? rows : rows.filter { $0.key.localizedCaseInsensitiveContains(search) || $0.value.localizedCaseInsensitiveContains(search) }
    }

    private func copy() {
        guard let report else { return }
        var lines: [String] = []
        for section in report.sections {
            lines.append("[\(section.title)]")
            lines += section.rows.map { "\($0.key): \($0.value)" }
            lines.append("")
        }
        if !report.metadata.isEmpty {
            lines.append("[Meta veriler]")
            lines += report.metadata.map { "\($0.key): \($0.value)" }
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
    }
}
