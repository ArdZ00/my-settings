import Foundation
import NashiCore
import MySettingsKit

/// Araçlar çarkındaki bir araç. Hangi dosyalara uyduğunu kendisi bildirir;
/// çark yalnızca seçili dosyalara uyan araçları gösterir.
struct WheelTool {
    let id: String
    let title: String
    let symbol: String
    /// Seçili dosyalar (hepsi) ve kategorileri verilir.
    let applies: (_ files: [URL], _ categories: [FileCategory]) -> Bool
    let run: @MainActor (_ files: [URL]) -> Void
}

/// Yeni bir araç eklemek için `all` listesine bir giriş eklemek yeterli.
/// Sıra, çarktaki yaprak sırasıdır.
@MainActor enum WheelToolRegistry {
    static func tools(for files: [URL]) -> [WheelTool] {
        let categories = files.map(FileCategory.detect)
        return all.filter { $0.applies(files, categories) }
    }

    private static func every(_ category: FileCategory) -> ([URL], [FileCategory]) -> Bool {
        { _, c in !c.isEmpty && c.allSatisfy { $0 == category } }
    }
    private static let converter = Converter.shared

    static let all: [WheelTool] = [
        // Görsel
        WheelTool(id: "extractText", title: "Metni çıkar", symbol: "text.viewfinder",
                  applies: { files, c in every(.image)(files, c) || every(.pdf)(files, c) },
                  run: { ToolLauncher.textTools(.ocr, files: $0) }),
        WheelTool(id: "compressImage", title: "Sıkıştır", symbol: "arrow.down.right.and.arrow.up.left",
                  applies: { files, c in every(.image)(files, c) && files.allSatisfy(ImageFiles.isEditable) },
                  run: { ToolLauncher.compressImages($0) }),
        WheelTool(id: "resizeImage", title: "Boyutlandır", symbol: "aspectratio",
                  applies: { files, c in every(.image)(files, c) && files.allSatisfy(ImageFiles.isEditable) },
                  run: { ToolLauncher.resizeImages($0) }),
        WheelTool(id: "createPDF", title: "PDF oluştur", symbol: "doc.badge.plus",
                  applies: { files, c in files.count > 1 && every(.image)(files, c) },
                  run: { converter.runTool($0, kind: .createPDF) }),
        // Video
        WheelTool(id: "muteVideo", title: "Sesi kaldır", symbol: "speaker.slash.fill",
                  applies: { files, c in every(.video)(files, c) && files.allSatisfy { $0.pathExtension.lowercased() != "gif" } },
                  run: { converter.runTool($0, kind: .muteVideo) }),
        // PDF
        WheelTool(id: "editPDF", title: "PDF Merkezi", symbol: "doc.richtext",
                  applies: { files, c in files.count == 1 && every(.pdf)(files, c) },
                  run: { ToolLauncher.pdfCenter($0[0]) }),
        WheelTool(id: "mergePDF", title: "Birleştir", symbol: "doc.on.doc",
                  applies: { files, c in files.count > 1 && every(.pdf)(files, c) },
                  run: { converter.runTool($0, kind: .mergePDF) }),
        WheelTool(id: "splitPDF", title: "Sayfalara böl", symbol: "rectangle.split.2x1",
                  applies: every(.pdf),
                  run: { converter.runTool($0, kind: .splitPDF) }),
        // Markdown
        WheelTool(id: "markdown", title: "Önizle", symbol: "text.document",
                  applies: { files, _ in files.count == 1 && ["md", "markdown", "mdown", "mkd"].contains(files[0].pathExtension.lowercased()) },
                  run: { ToolLauncher.textTools(.markdown, files: $0) }),
        // Arşiv
        WheelTool(id: "extractArchive", title: "Arşivi aç", symbol: "archivebox",
                  applies: every(.archive),
                  run: { converter.runTool($0, kind: .extractArchive) }),
        // Her dosya türü
        WheelTool(id: "rename", title: "Yeniden adlandır", symbol: "pencil",
                  applies: { files, _ in !files.isEmpty },
                  run: { ToolLauncher.batchRename($0) }),
        WheelTool(id: "info", title: "Bilgi", symbol: "info.circle",
                  applies: { files, _ in files.count == 1 },
                  run: { ToolLauncher.fileInfo($0) }),
    ]
}
