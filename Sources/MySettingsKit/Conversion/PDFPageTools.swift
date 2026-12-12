import ConversionKit
import CPDFium
import Foundation
import ImageIO

/// Dosya düzeyinde PDF işleri: birleştirme, sayfalara bölme, sayfaları görsele çevirme.
/// Sayfalar PDFium ile kopyalanır; içerik, bağlantılar ve açıklamalar yeniden çizilmeden taşınır.
/// Orijinal dosyalara dokunulmaz.
public enum PDFPageTools {
    /// Seçili PDF'leri sırayla tek dosyada birleştirir: "<ilk dosya> - Merged.pdf".
    public static func merge(_ inputs: [URL], cancel: CancellationFlag = CancellationFlag(),
                             progress: ((Double) -> Void)? = nil) throws -> URL {
        guard let first = inputs.first else { throw ConversionError.badInput("Birleştirmek için PDF seçin.") }
        let documents = try inputs.map { try open($0) }
        let data = try assemble(documents.map { ($0, Array(0..<$0.pageCount)) }, cancel: cancel)
        progress?(1)
        return try publish(data, as: OutputNaming.freeURL(for: first, extension: "pdf", suffix: " - Merged"))
    }

    /// Her sayfayı ayrı bir PDF olarak "<ad> - Pages" klasörüne kaydeder ("Pages 001-001.pdf" …).
    public static func split(_ input: URL, pagesPerFile: Int = 1, cancel: CancellationFlag = CancellationFlag(),
                             progress: ((Double) -> Void)? = nil) throws -> [URL] {
        let document = try open(input)
        let count = document.pageCount
        let chunk = max(1, pagesPerFile)
        return try inNewFolder(for: input) { folder in
            var outputs: [URL] = []
            for start in stride(from: 0, to: count, by: chunk) {
                try cancel.throwIfCancelled()
                let pages = Array(start..<min(start + chunk, count))
                let data = try assemble([(document, pages)], cancel: cancel)
                let name = String(format: "Pages %03d-%03d.pdf", pages[0] + 1, pages[pages.count - 1] + 1)
                let url = folder.appendingPathComponent(name)
                try data.write(to: url, options: .withoutOverwriting)
                outputs.append(url)
                progress?(Double(pages.last! + 1) / Double(count))
            }
            return outputs
        }
    }

    /// Sayfaları PNG ya da JPG olarak "<ad> - Pages" klasörüne çizer ("Page 001.png" …).
    public static func renderPages(_ input: URL, format: String, dpi: Double = 300, quality: Double = 0.85,
                                   outputFolder: URL? = nil, cancel: CancellationFlag = CancellationFlag(),
                                   progress: ((Double) -> Void)? = nil) throws -> [URL] {
        let format = format.lowercased() == "jpeg" ? "jpg" : format.lowercased()
        guard ["png", "jpg"].contains(format) else { throw ConversionError.notSupported("PDF yalnızca PNG ya da JPG'ye çizilebilir.") }
        let document = try open(input)
        let count = document.pageCount
        return try inNewFolder(for: input, in: outputFolder) { folder in
            var outputs: [URL] = []
            for index in 0..<count {
                try cancel.throwIfCancelled()
                let size = document.pageSize(index)
                let scale = min(dpi / 72, 32_000 / max(1, Double(max(size.width, size.height))))
                let image = try document.render(page: index, scale: scale)
                let url = folder.appendingPathComponent(String(format: "Page %03d.%@", index + 1, format))
                guard let destination = CGImageDestinationCreateWithURL(url as CFURL, (format == "png" ? "public.png" : "public.jpeg") as CFString, 1, nil) else {
                    throw ConversionError.failed("Sayfa görseli yazılamadı.")
                }
                let effectiveDPI = scale * 72
                CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality,
                                                                kCGImagePropertyDPIWidth: effectiveDPI,
                                                                kCGImagePropertyDPIHeight: effectiveDPI] as CFDictionary)
                guard CGImageDestinationFinalize(destination) else { throw ConversionError.failed("Sayfa görseli yazılamadı.") }
                outputs.append(url)
                progress?(Double(index + 1) / Double(count))
            }
            return outputs
        }
    }

    // MARK: - Yardımcılar

    static func open(_ url: URL) throws -> PDFiumDocument {
        do {
            let document = try PDFiumDocument(url: url)
            guard document.pageCount > 0 else { throw ConversionError.badInput("\(url.lastPathComponent) hiç sayfa içermiyor.") }
            return document
        } catch PDFEditError.passwordRequired {
            throw ConversionError.badInput("\(url.lastPathComponent) parolalı. Önce PDF Merkezi'nde parolasını kaldırın.")
        } catch let error as PDFEditError {
            throw ConversionError.badInput("\(url.lastPathComponent) açılamadı: \(error.localizedDescription)")
        }
    }

    /// Verilen belgelerden seçili sayfaları (sırayla) yeni bir PDF'e kopyalar.
    static func assemble(_ parts: [(PDFiumDocument, [Int])], cancel: CancellationFlag) throws -> Data {
        try PDFium.sync {
            guard let target = FPDF_CreateNewDocument() else { throw ConversionError.failed("PDF oluşturulamadı.") }
            defer { FPDF_CloseDocument(target) }
            var inserted: Int32 = 0
            for (source, pages) in parts {
                try cancel.throwIfCancelled()
                var indices = pages.map { Int32($0) }
                let ok = indices.withUnsafeMutableBufferPointer { buffer in
                    FPDF_ImportPagesByIndex(target, source.handle, buffer.baseAddress, UInt(buffer.count), inserted)
                }
                guard ok != 0 else { throw ConversionError.failed("PDF sayfaları kopyalanamadı.") }
                inserted += Int32(pages.count)
            }
            if let first = parts.first?.0 { _ = FPDF_CopyViewerPreferences(target, first.handle) }
            return try PDFiumDocument.write(target)
        }
    }

    /// Sonucu önce geçici dosyaya yazar, sonra çakışmasız adla hedef klasöre taşır.
    static func publish(_ data: Data, as planned: URL) throws -> URL {
        let scratch = try OutputNaming.scratchFolder()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let staged = scratch.appendingPathComponent(planned.lastPathComponent)
        try data.write(to: staged)
        return try OutputNaming.move(staged, into: planned.deletingLastPathComponent())
    }

    /// "<ad> - Pages" klasörünü geçici olarak hazırlar; iş başarılıysa yerine taşır, değilse siler.
    static func inNewFolder(for input: URL, in directory: URL? = nil, _ body: (URL) throws -> [URL]) throws -> [URL] {
        let scratch = try OutputNaming.scratchFolder()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let planned = OutputNaming.freeURL(for: input, extension: "", suffix: " - Pages", in: directory)
        let staged = scratch.appendingPathComponent(planned.lastPathComponent, isDirectory: true)
        try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: true)
        let files = try body(staged)
        let final = try OutputNaming.move(staged, into: planned.deletingLastPathComponent())
        return files.map { final.appendingPathComponent($0.lastPathComponent) }
    }
}

extension PDFiumDocument {
    /// Ham bir PDFium belgesini veri olarak yazar (PDFium.sync içinde çağrılmalı).
    static func write(_ document: FPDF_DOCUMENT) throws -> Data {
        PDFium.writeBuffer = Data()
        defer { PDFium.writeBuffer = Data() }
        var writer = FPDF_FILEWRITE()
        writer.version = 1
        writer.WriteBlock = { _, data, size in
            guard let data else { return 0 }
            PDFium.writeBuffer.append(data.assumingMemoryBound(to: UInt8.self), count: Int(size))
            return 1
        }
        guard FPDF_SaveAsCopy(document, &writer, FPDF_DWORD(FPDF_NO_INCREMENTAL)) != 0 else {
            throw ConversionError.failed("PDF kaydedilemedi.")
        }
        return PDFium.writeBuffer
    }
}
