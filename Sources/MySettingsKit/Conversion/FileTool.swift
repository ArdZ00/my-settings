import ConversionKit
import Foundation

/// Pencere açmadan, varsayılan ayarlarla dosyalar üzerinde çalışan araçlar (çarktan başlatılır).
public enum FileTool: String, CaseIterable, Sendable {
    case muteVideo, extractArchive, createPDF, mergePDF, splitPDF

    public var title: String {
        switch self {
        case .muteVideo: return "Sesi kaldır"
        case .extractArchive: return "Arşivi aç"
        case .createPDF: return "PDF oluştur"
        case .splitPDF: return "PDF'i böl"
        case .mergePDF: return "PDF'leri birleştir"
        }
    }

    /// Aracı çalıştırır ve oluşan dosya/klasörleri döndürür. Girdilere dokunulmaz.
    public func run(_ inputs: [URL], cancel: CancellationFlag = CancellationFlag(),
                    progress: ((Double?) -> Void)? = nil) throws -> [URL] {
        guard !inputs.isEmpty else { throw ConversionError.badInput("En az bir dosya seçin.") }
        switch self {
        case .createPDF:
            // Çıktı ilk görselin adını alır: "Tatil.jpg" → "Tatil.pdf".
            let output = OutputNaming.freeURL(for: inputs[0], extension: "pdf")
            return [try ImagePDF.make(from: inputs, to: output, cancel: cancel, progress: { progress?($0) })]
        case .mergePDF:
            return [try PDFPageTools.merge(inputs, cancel: cancel, progress: { progress?($0) })]
        case .muteVideo, .extractArchive, .splitPDF:
            var outputs: [URL] = []
            for (index, input) in inputs.enumerated() {
                try cancel.throwIfCancelled()
                let share: (Double?) -> Void = { value in progress?(value.map { (Double(index) + $0) / Double(inputs.count) }) }
                switch self {
                case .muteVideo: outputs.append(try MediaConverter.mute(input, cancel: cancel, progress: share))
                case .extractArchive: outputs.append(try ArchiveTools.extract(input, cancel: cancel))
                default: outputs += try PDFPageTools.split(input, cancel: cancel, progress: { share($0) })
                }
                progress?(Double(index + 1) / Double(inputs.count))
            }
            return outputs
        }
    }
}
