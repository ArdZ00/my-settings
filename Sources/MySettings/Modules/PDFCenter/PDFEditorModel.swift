import AppKit
import PDFKit
import SwiftUI
import ConversionKit
import MySettingsKit

/// PDF Merkezi penceresinin durumu. Belge işlemleri `PDFWorkingCopy` üzerinden yapılır
/// (geri al/yinele, kaynak dosyayı koruma); bu sınıf araç seçimi ve arayüz durumunu tutar.
@MainActor final class PDFEditorModel: ObservableObject {
    enum Tool: String, CaseIterable, Identifiable {
        case select, editText, addText, redact, image
        case highlight, underline, strike, note, textBox, rectangle, ellipse, line, arrow, ink
        var id: String { rawValue }

        /// Gerçek PDF içeriğini değiştirir (açıklama katmanı değil).
        var changesContent: Bool { [.editText, .addText, .redact, .image].contains(self) }

        var title: String {
            switch self {
            case .select: "Seç ve gez"
            case .editText: "Metni düzenle"
            case .addText: "Metin ekle"
            case .redact: "Karart (kalıcı sil)"
            case .image: "Görsel / İmza"
            case .highlight: "Vurgula"
            case .underline: "Altını çiz"
            case .strike: "Üstünü çiz"
            case .note: "Not"
            case .textBox: "Metin kutusu"
            case .rectangle: "Dikdörtgen"
            case .ellipse: "Elips"
            case .line: "Çizgi"
            case .arrow: "Ok"
            case .ink: "Kalem"
            }
        }

        var symbol: String {
            switch self {
            case .select: "cursorarrow"
            case .editText: "character.cursor.ibeam"
            case .addText: "textformat"
            case .redact: "rectangle.fill"
            case .image: "signature"
            case .highlight: "highlighter"
            case .underline: "underline"
            case .strike: "strikethrough"
            case .note: "note.text"
            case .textBox: "character.textbox"
            case .rectangle: "rectangle"
            case .ellipse: "circle"
            case .line: "line.diagonal"
            case .arrow: "arrow.up.right"
            case .ink: "pencil.tip"
            }
        }

        /// Fareyi kendimiz işleriz (diğerlerinde PDFView'in metin seçimi çalışır).
        var customMouse: Bool { ![.select, .highlight, .underline, .strike].contains(self) }
        var dragsRect: Bool { [.redact, .textBox, .rectangle, .ellipse, .image].contains(self) }
        var dragsLine: Bool { [.line, .arrow].contains(self) }
    }

    struct Banner: Identifiable {
        enum Kind { case info, success, warning, error }
        let id = UUID()
        let kind: Kind
        let text: String
    }

    struct Busy {
        let title: String
        var progress: Double?
        let token: CancellationFlag
    }

    let copy: PDFWorkingCopy
    weak var pdfView: EditorPDFView?

    @Published var tool: Tool = .select { didSet { toolChanged(from: oldValue) } }
    @Published var selectedPages: Set<Int> = [0]
    @Published var currentPage = 0
    @Published var banner: Banner?
    @Published var busy: Busy?
    @Published var showSaveSheet = false
    @Published var showCompressSheet = false
    @Published var showSignaturePad = false
    @Published var metadataDraft = PDFWorkingCopy.Metadata()

    // Ortak çizim ayarları (katman araçları)
    @Published var color = Color(red: 1, green: 0.85, blue: 0.1)
    @Published var lineWidth: Double = 2
    @Published var fillShapes = false
    @Published var noteText = ""

    // Metin (içerik)
    @Published var newText = ""
    @Published var fontFace = PDFFontFace.standard
    @Published var fontSize: Double = 12
    @Published var textColor = Color.black

    // Metin düzenleme
    @Published var selectedText: PDFTextItem? { didSet { loadTextSelection() } }
    @Published var editingText = ""
    @Published var editFont: PDFFontChoice = .original
    @Published var editSize: Double = 12
    @Published var editColor = Color.black

    // Karartma
    @Published var pendingRedactions: [Int: [CGRect]] = [:]
    @Published var redactSearch = ""
    @Published var clearMetadataOnRedact = true

    // Görsel / imza
    @Published var placingImage: NSImage?
    @Published var placingImageName = ""
    @Published var savedSignatures: [URL] = []

    private var textCache: [Int: [PDFTextItem]] = [:]
    private var reader: (revision: Int, doc: PDFiumDocument)?
    private var thumbnails: [Int: NSImage] = [:]
    private var thumbnailRevision = -1

    init(copy: PDFWorkingCopy) {
        self.copy = copy
        metadataDraft = copy.metadata
        reloadSignatures()
    }

    var title: String { copy.sourceURL.lastPathComponent + (copy.isDirty ? " — düzenlendi" : "") }
    var document: PDFDocument { copy.document }
    var pageCount: Int { copy.pageCount }
    var revision: Int { copy.revision }

    // MARK: Geçmiş

    func undo() { guard copy.canUndo, busy == nil else { return }; copy.undo(); documentReplaced(); say(.info, "Geri alındı.") }
    func redo() { guard copy.canRedo, busy == nil else { return }; copy.redo(); documentReplaced(); say(.info, "Yinelendi.") }

    /// Belge nesnesi yenilendiğinde (PDFium işlemi, geri al) görünümü güncelle; sayfa konumunu koru.
    func documentReplaced() {
        textCache = [:]
        selectedText = nil
        metadataDraft = copy.metadata
        let page = currentPage
        if let view = pdfView, view.document !== copy.document {
            view.document = copy.document
            if let p = copy.document.page(at: min(page, max(0, pageCount - 1))) { view.go(to: p) }
        }
        selectedPages = selectedPages.filter { $0 < pageCount }
        if selectedPages.isEmpty { selectedPages = [min(page, pageCount - 1)] }
        objectWillChange.send()
        pdfView?.overlay.needsDisplay = true
    }

    /// PDFKit ile `document` değiştirildikten sonra.
    func commitAnnotation(_ label: String) {
        copy.commitDocumentChange(label)
        objectWillChange.send()
    }

    func say(_ kind: Banner.Kind, _ text: String) { banner = Banner(kind: kind, text: text) }

    func fail(_ error: Error) {
        if (error as? PDFEditError) == .cancelled { say(.info, "İşlem iptal edildi; belge değişmedi."); return }
        say(.error, error.localizedDescription)
    }

    private func toolChanged(from old: Tool) {
        if old == .editText { selectedText = nil }
        pdfView?.clearSelection()
        pdfView?.overlay.needsDisplay = true
        pdfView?.window?.invalidateCursorRects(for: pdfView!)
        switch tool {
        case .editText: say(.info, "Gerçek metin düzenleme: düzenlenebilir metinler mavi kutuyla gösterilir. Bir kutuya tıklayın.")
        case .addText: say(.info, "Sağ panelde metni yazın, sonra sayfada yerleştirmek istediğiniz yere tıklayın.")
        case .redact: say(.warning, "Karartılacak alanları sürükleyerek ya da sağdan arayarak işaretleyin. \"Karartmayı uygula\" ile alttaki metin ve görüntü belgeden SİLİNİR.")
        case .image: if placingImage == nil { say(.info, "Sağ panelden bir görsel ya da imza seçin, sonra sayfada alan çizin.") }
        case .highlight, .underline, .strike: say(.info, "Metni seçin; seçim bırakıldığında işaretlenir.")
        case .note: say(.info, "Notu eklemek istediğiniz yere tıklayın.")
        case .ink: say(.info, "Sayfa üzerinde serbestçe çizin.")
        case .textBox, .rectangle, .ellipse: say(.info, "Sayfada sürükleyerek alan çizin.")
        case .line, .arrow: say(.info, "Başlangıçtan bitişe sürükleyin.")
        case .select: banner = nil
        }
    }

    // MARK: Sayfa küçük resimleri

    func thumbnail(_ index: Int) -> NSImage? {
        if thumbnailRevision != copy.revision { thumbnails = [:]; thumbnailRevision = copy.revision }
        if let cached = thumbnails[index] { return cached }
        guard let page = document.page(at: index) else { return nil }
        let image = page.thumbnail(of: NSSize(width: 220, height: 280), for: .cropBox)
        thumbnails[index] = image
        return image
    }

    func go(to index: Int) {
        guard let page = document.page(at: index) else { return }
        pdfView?.go(to: page)
        currentPage = index
    }

    // MARK: Metin nesneleri (gerçek içerik)

    func textItems(page index: Int) -> [PDFTextItem] {
        if let cached = textCache[index] { return cached }
        let items: [PDFTextItem]
        do {
            if reader?.revision != copy.revision { reader = (copy.revision, try PDFiumDocument(data: copy.data)) }
            items = try reader!.doc.textItems(page: index)
        } catch {
            items = []
        }
        textCache[index] = items
        return items
    }

    func textItem(at point: CGPoint, page: Int) -> PDFTextItem? {
        textItems(page: page)
            .filter { $0.bounds.insetBy(dx: -2, dy: -2).contains(point) }
            .min { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
    }

    private func loadTextSelection() {
        guard let item = selectedText else { return }
        editingText = item.text
        editSize = item.fontSize
        editColor = Color(red: item.color.red, green: item.color.green, blue: item.color.blue)
        editFont = .original
        pdfView?.overlay.needsDisplay = true
    }

    func applyTextEdit() {
        guard let item = selectedText else { return }
        let text = editingText, font = editFont
        let size = abs(editSize - item.fontSize) > 0.05 ? editSize : nil
        let color = editColor.pdfColor
        let colorChanged = color.rgba255 != item.color.rgba255
        do {
            let result = try copy.edit("Metni düzenle") { doc in
                try doc.replaceText(item, with: text, font: font, size: size, color: colorChanged ? color : nil)
            }
            documentReplaced()
            var message = result.keptOriginalFont
                ? "Metin değiştirildi; orijinal yazı tipi (\(result.fontUsed)) korundu."
                : "Metin değiştirildi. Orijinal yazı tipi bu harfleri içermediği için \"\(result.fontUsed)\" kullanıldı."
            if result.widthRatio > 1.15 { message += " Yeni metin %\(Int((result.widthRatio - 1) * 100)) daha geniş; yanındaki içerikle çakışıp çakışmadığını kontrol edin." }
            say(result.keptOriginalFont ? .success : .warning, message)
        } catch { fail(error) }
    }

    func deleteSelectedText() {
        guard let item = selectedText else { return }
        do {
            try copy.edit("Metni sil") { try $0.deleteText(item) }
            documentReplaced()
            say(.success, "Metin belgeden silindi.")
        } catch { fail(error) }
    }

    func addText(at point: CGPoint, page: Int) {
        let text = newText.trimmingCharacters(in: .newlines)
        guard !text.isEmpty else { say(.warning, "Önce sağ paneldeki kutuya eklenecek metni yazın."); return }
        let face = fontFace, size = fontSize, color = textColor.pdfColor
        do {
            // Tıklanan nokta metnin sol üstü olsun.
            try copy.edit("Metin ekle") { try $0.addText(text, page: page, at: CGPoint(x: point.x, y: point.y - size * 0.8), font: face, size: size, color: color) }
            documentReplaced()
            say(.success, "Metin PDF içeriğine eklendi (\(face.name), \(Int(size)) pt).")
        } catch { fail(error) }
    }

    // MARK: Karartma

    var pendingRedactionCount: Int { pendingRedactions.values.reduce(0) { $0 + $1.count } }

    func addRedaction(_ rect: CGRect, page: Int) {
        guard rect.width > 2, rect.height > 2 else { return }
        pendingRedactions[page, default: []].append(rect)
        pdfView?.overlay.needsDisplay = true
    }

    func markSearchResults() {
        let term = redactSearch.trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty else { return }
        var count = 0
        for selection in document.findString(term, withOptions: [.caseInsensitive]) {
            for line in selection.selectionsByLine() {
                for page in line.pages {
                    let index = document.index(for: page)
                    pendingRedactions[index, default: []].append(line.bounds(for: page).insetBy(dx: -1, dy: -1))
                    count += 1
                }
            }
        }
        pdfView?.overlay.needsDisplay = true
        say(count > 0 ? .info : .warning, count > 0 ? "\"\(term)\" için \(count) alan işaretlendi. Kontrol edip \"Karartmayı uygula\"ya basın." : "\"\(term)\" bulunamadı.")
    }

    func clearRedactions() {
        pendingRedactions = [:]
        pdfView?.overlay.needsDisplay = true
    }

    func applyRedactions() {
        let pending = pendingRedactions.filter { !$0.value.isEmpty }
        guard !pending.isEmpty else { return }
        let clearMetadata = clearMetadataOnRedact
        do {
            let report = try copy.edit("Karart (\(pendingRedactionCount) alan)") { doc in
                var total = PDFRedactionReport()
                for (page, rects) in pending.sorted(by: { $0.key < $1.key }) {
                    let r = try doc.redact(page: page, rects: rects)
                    total.removedTextObjects += r.removedTextObjects; total.splitTextObjects += r.splitTextObjects
                    total.maskedImages += r.maskedImages; total.removedImages += r.removedImages
                    total.removedGraphics += r.removedGraphics; total.removedAnnotations += r.removedAnnotations
                }
                return total
            }
            if clearMetadata { copy.setMetadata(PDFWorkingCopy.Metadata(), label: "Belge bilgilerini temizle") }
            pendingRedactions = [:]
            documentReplaced()
            var parts: [String] = []
            if report.removedTextObjects + report.splitTextObjects > 0 { parts.append("\(report.removedTextObjects + report.splitTextObjects) metin parçası") }
            if report.maskedImages + report.removedImages > 0 { parts.append("\(report.maskedImages + report.removedImages) görsel") }
            if report.removedGraphics > 0 { parts.append("\(report.removedGraphics) çizim") }
            if report.removedAnnotations > 0 { parts.append("\(report.removedAnnotations) açıklama") }
            say(.success, "Karartıldı ve doğrulandı: " + (parts.isEmpty ? "alanlarda içerik yoktu, siyah kutu eklendi." : parts.joined(separator: ", ") + " belgeden silindi.")
                + (clearMetadata ? " Belge bilgileri de temizlendi." : "") + " Kaydedince kalıcı olur.")
        } catch { fail(error) }
    }

    // MARK: Görsel / imza

    var signaturesFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("My Settings/Signatures", isDirectory: true)
    }

    func reloadSignatures() {
        savedSignatures = ((try? FileManager.default.contentsOfDirectory(at: signaturesFolder, includingPropertiesForKeys: [.creationDateKey])) ?? [])
            .filter { $0.pathExtension == "png" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    func chooseImageFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.message = "Sayfaya yerleştirilecek görseli seçin"
        guard panel.runModal() == .OK, let url = panel.url, let image = NSImage(contentsOf: url) else { return }
        usePlacingImage(image, name: url.lastPathComponent)
    }

    func usePlacingImage(_ image: NSImage, name: String) {
        placingImage = image
        placingImageName = name
        tool = .image
        say(.info, "\"\(name)\" seçildi. Sayfada yerleştirmek istediğiniz alanı sürükleyin.")
    }

    func saveSignature(_ image: NSImage) {
        try? FileManager.default.createDirectory(at: signaturesFolder, withIntermediateDirectories: true)
        let formatter = DateFormatter(); formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let url = signaturesFolder.appendingPathComponent("İmza \(formatter.string(from: Date())).png")
        if let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: url)
        }
        reloadSignatures()
    }

    func deleteSignature(_ url: URL) {
        try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
        reloadSignatures()
    }

    func placeImage(in rect: CGRect, page: Int) {
        guard let image = placingImage, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            say(.warning, "Önce sağ panelden bir görsel ya da imza seçin."); return
        }
        // Görselin en-boy oranını koru: çizilen alanın içine sığdır.
        let aspect = CGFloat(cg.width) / CGFloat(cg.height)
        var r = rect
        if r.width / r.height > aspect { r.size.width = r.height * aspect } else { r.size.height = r.width / aspect }
        r.origin.y = rect.maxY - r.height
        guard r.width > 4, r.height > 4 else { return }
        do {
            try copy.edit("Görsel ekle") { try $0.insertImage(cg, page: page, in: r) }
            documentReplaced()
            say(.success, "\"\(placingImageName)\" sayfa içeriğine yerleştirildi.")
        } catch { fail(error) }
    }

    // MARK: Açıklamalar (katman)

    func addMarkup(_ selection: PDFSelection) {
        let type: PDFAnnotationSubtype = tool == .highlight ? .highlight : tool == .underline ? .underline : .strikeOut
        var added = 0
        for line in selection.selectionsByLine() {
            for page in line.pages {
                let bounds = line.bounds(for: page)
                guard bounds.width > 1 else { continue }
                let annotation = PDFAnnotation(bounds: bounds, forType: type, withProperties: nil)
                annotation.color = NSColor(color).withAlphaComponent(type == .highlight ? 0.45 : 1)
                page.addAnnotation(annotation)
                added += 1
            }
        }
        guard added > 0 else { return }
        commitAnnotation(tool.title)
    }

    func addNote(at point: CGPoint, page: PDFPage) {
        let annotation = PDFAnnotation(bounds: CGRect(x: point.x - 10, y: point.y - 10, width: 20, height: 20), forType: .text, withProperties: nil)
        annotation.contents = noteText.isEmpty ? "Not" : noteText
        annotation.color = NSColor(color)
        page.addAnnotation(annotation)
        commitAnnotation("Not ekle")
    }

    func addShape(_ rect: CGRect, page: PDFPage) {
        guard rect.width > 2, rect.height > 2 else { return }
        let border = PDFBorder(); border.lineWidth = lineWidth
        switch tool {
        case .textBox:
            let a = PDFAnnotation(bounds: rect, forType: .freeText, withProperties: nil)
            a.contents = newText.isEmpty ? "Metin" : newText
            a.font = NSFont.systemFont(ofSize: fontSize)
            a.fontColor = NSColor(textColor)
            a.color = fillShapes ? NSColor(color).withAlphaComponent(0.25) : .clear
            a.border = border
            page.addAnnotation(a)
        case .rectangle, .ellipse:
            let a = PDFAnnotation(bounds: rect.insetBy(dx: -lineWidth / 2, dy: -lineWidth / 2), forType: tool == .rectangle ? .square : .circle, withProperties: nil)
            a.color = NSColor(color)
            if fillShapes { a.interiorColor = NSColor(color).withAlphaComponent(0.3) }
            a.border = border
            page.addAnnotation(a)
        default: return
        }
        commitAnnotation(tool.title)
    }

    func addLine(from start: CGPoint, to end: CGPoint, page: PDFPage) {
        guard hypot(end.x - start.x, end.y - start.y) > 3 else { return }
        let pad = lineWidth * 4 + 4
        let bounds = CGRect(x: min(start.x, end.x) - pad, y: min(start.y, end.y) - pad,
                            width: abs(end.x - start.x) + pad * 2, height: abs(end.y - start.y) + pad * 2)
        let a = PDFAnnotation(bounds: bounds, forType: .line, withProperties: nil)
        a.startPoint = CGPoint(x: start.x - bounds.minX, y: start.y - bounds.minY)
        a.endPoint = CGPoint(x: end.x - bounds.minX, y: end.y - bounds.minY)
        a.endLineStyle = tool == .arrow ? .openArrow : .none
        a.color = NSColor(color)
        let border = PDFBorder(); border.lineWidth = lineWidth
        a.border = border
        page.addAnnotation(a)
        commitAnnotation(tool.title)
    }

    func addInk(_ points: [CGPoint], page: PDFPage) {
        guard points.count > 1 else { return }
        let xs = points.map(\.x), ys = points.map(\.y)
        let pad = lineWidth + 2
        let bounds = CGRect(x: xs.min()! - pad, y: ys.min()! - pad, width: xs.max()! - xs.min()! + pad * 2, height: ys.max()! - ys.min()! + pad * 2)
        let path = NSBezierPath()
        path.move(to: CGPoint(x: points[0].x - bounds.minX, y: points[0].y - bounds.minY))
        for p in points.dropFirst() { path.line(to: CGPoint(x: p.x - bounds.minX, y: p.y - bounds.minY)) }
        path.lineWidth = lineWidth
        let a = PDFAnnotation(bounds: bounds, forType: .ink, withProperties: nil)
        a.add(path)
        a.color = NSColor(color)
        let border = PDFBorder(); border.lineWidth = lineWidth
        a.border = border
        page.addAnnotation(a)
        commitAnnotation("Kalem")
    }

    // MARK: Sayfa işlemleri

    var targetPages: [Int] { selectedPages.isEmpty ? [currentPage] : selectedPages.sorted() }

    func rotate(_ degrees: Int) { copy.rotate(targetPages, by: degrees); documentReplacedKeepingView() }
    func duplicate() { copy.duplicatePages(targetPages); documentReplacedKeepingView() }
    func insertBlank() { copy.insertBlankPage(after: targetPages.last ?? currentPage); documentReplacedKeepingView() }

    func deletePages() {
        let pages = targetPages
        do {
            try copy.deletePages(pages)
            selectedPages = [min(pages.first ?? 0, pageCount - 1)]
            documentReplacedKeepingView()
            say(.info, pages.count == 1 ? "Sayfa silindi (geri alınabilir)." : "\(pages.count) sayfa silindi (geri alınabilir).")
        } catch { fail(error) }
    }

    func move(from source: IndexSet, to destination: Int) {
        copy.movePages(source, to: destination)
        documentReplacedKeepingView()
    }

    func insertFromFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf, .image]
        panel.allowsMultipleSelection = true
        panel.message = "Eklenecek PDF ya da görselleri seçin (seçili sayfadan sonra eklenir)"
        guard panel.runModal() == .OK else { return }
        var after = targetPages.last ?? currentPage
        do {
            for url in panel.urls {
                let before = pageCount
                try copy.insertPages(from: url, after: after)
                after += pageCount - before
            }
            documentReplacedKeepingView()
        } catch { fail(error) }
    }

    func extractSelected() {
        let pages = targetPages
        guard let data = copy.extractPages(pages) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.directoryURL = copy.sourceURL.deletingLastPathComponent()
        panel.nameFieldStringValue = copy.sourceURL.deletingPathExtension().lastPathComponent + " - Sayfa " + pageList(pages) + ".pdf"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try data.write(to: url, options: .atomic)
            say(.success, "\(pages.count) sayfa \"\(url.lastPathComponent)\" olarak kaydedildi.")
        } catch { fail(error) }
    }

    func pageList(_ pages: [Int]) -> String {
        pages.count > 3 ? "\(pages.first! + 1)-\(pages.last! + 1)" : pages.map { String($0 + 1) }.joined(separator: ",")
    }

    /// PDFKit sayfa işlemlerinde belge nesnesi aynı kalır; görünüm yenilenir.
    private func documentReplacedKeepingView() {
        textCache = [:]
        pdfView?.layoutDocumentView()
        objectWillChange.send()
        pdfView?.overlay.needsDisplay = true
    }

    // MARK: Belge araçları

    func applyMetadata() {
        copy.setMetadata(metadataDraft)
        objectWillChange.send()
        say(.success, "Belge bilgileri güncellendi.")
    }

    /// Ağır işi arka planda çalıştırır; ilerleme ve iptal gösterilir.
    func runInBackground(_ title: String, label: String,
                         work: @escaping @Sendable (Data, CancellationFlag, @escaping @Sendable (Double) -> Void) throws -> (Data?, String)) {
        guard busy == nil else { return }
        let token = CancellationFlag()
        busy = Busy(title: title, progress: 0, token: token)
        let data = copy.data
        Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try work(data, token) { p in Task { @MainActor in self.busy?.progress = p } } }
            }.value
            busy = nil
            switch result {
            case .success((let newData, let message)):
                if token.isRaised { say(.info, "İşlem iptal edildi; belge değişmedi."); return }
                if let newData {
                    copy.commit(newData, label: label)
                    documentReplaced()
                    say(.success, message)
                } else {
                    say(.info, message)
                }
            case .failure(let error):
                fail(error)
            }
        }
    }

    func runOCR(allPages: Bool = false) {
        let pages: [Int]
        do {
            let reader = try PDFiumDocument(data: copy.data)
            let missing = reader.pagesWithoutText()
            pages = allPages ? Array(0..<pageCount) : missing
        } catch { fail(error); return }
        guard !pages.isEmpty else {
            let alert = NSAlert()
            alert.messageText = "Tüm sayfalarda zaten metin katmanı var"
            alert.informativeText = "Belge taranmış görünmüyor. Yine de tüm sayfalar tanınsın mı? (Var olan metinlerin üzerine ikinci bir görünmez katman eklenir.)"
            alert.addButton(withTitle: "Tümünü tanı")
            alert.addButton(withTitle: "Vazgeç")
            if alert.runModal() == .alertFirstButtonReturn { runOCR(allPages: true) }
            return
        }
        let languages = AppSettings.shared.ocrLanguages
        runInBackground("Metin tanınıyor (\(pages.count) sayfa)…", label: "Metin tanıma (OCR)") { data, token, progress in
            let doc = try PDFiumDocument(data: data)
            let report = try doc.addOCRLayer(pages: pages, languages: languages, token: token, progress: progress)
            let pagesText = report.pages.count == 1 ? "1 sayfada" : "\(report.pages.count) sayfada"
            return (try doc.save(), "\(pagesText) \(report.words) kelime tanındı. Metin artık seçilebilir ve aranabilir; sayfa görüntüsü değişmedi.")
        }
    }

    func copyAllText() {
        let reader = try? PDFiumDocument(data: copy.data)
        let text = (0..<pageCount).map { reader?.text(page: $0) ?? "" }.joined(separator: "\n\n")
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            say(.warning, "Belgede metin yok. Taranmış bir belgeyse önce \"Metin tanı (OCR)\" çalıştırın."); return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        say(.success, "Belgenin tüm metni panoya kopyalandı (\(text.count) karakter).")
    }

    func compress(_ settings: PDFCompressionSettings) {
        let before = copy.data.count
        runInBackground("PDF sıkıştırılıyor…", label: "Sıkıştır") { data, token, progress in
            let doc = try PDFiumDocument(data: data)
            let report = try doc.recompressImages(settings, token: token, progress: progress)
            let out = try doc.save()
            guard report.recompressed > 0, out.count < before else {
                return (nil, "Sıkıştırılabilecek görsel bulunamadı; belge değişmedi.")
            }
            let fmt = ByteCountFormatter()
            return (out, "\(report.recompressed) görsel yeniden sıkıştırıldı: \(fmt.string(fromByteCount: Int64(before))) → \(fmt.string(fromByteCount: Int64(out.count))). Metin ve çizimler değişmedi.")
        }
    }

    func flatten() {
        do {
            let n = try copy.edit("Açıklamaları düzleştir") { try $0.flattenAnnotations() }
            documentReplaced()
            say(n > 0 ? .success : .info, n > 0 ? "\(n) sayfadaki açıklamalar sayfa içeriğine gömüldü." : "Düzleştirilecek açıklama yok.")
        } catch { fail(error) }
    }

    func exportImages(_ format: String) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = copy.sourceURL.deletingLastPathComponent()
        panel.prompt = "Buraya kaydet"
        panel.message = "Sayfa görüntülerinin kaydedileceği klasörü seçin"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let pages = selectedPages.count > 1 ? selectedPages.sorted() : Array(0..<pageCount)
        let base = copy.sourceURL.deletingPathExtension().lastPathComponent
        runInBackground("Sayfalar dışa aktarılıyor…", label: "") { data, token, progress in
            let urls = try PDFiumDocument(data: data).exportPages(pages, format: format, dpi: 200, baseName: base, to: folder, token: token, progress: progress)
            Task { @MainActor in
                if AppSettings.shared.revealOutputs { NSWorkspace.shared.activateFileViewerSelecting(urls) }
            }
            return (nil, "\(urls.count) sayfa \(format.uppercased()) olarak \"\(folder.lastPathComponent)\" klasörüne kaydedildi.")
        }
    }

    func exportText() {
        let reader = try? PDFiumDocument(data: copy.data)
        let text = (0..<pageCount).map { reader?.text(page: $0) ?? "" }.joined(separator: "\n\n")
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.directoryURL = copy.sourceURL.deletingLastPathComponent()
        panel.nameFieldStringValue = copy.sourceURL.deletingPathExtension().lastPathComponent + ".txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try text.write(to: url, atomically: true, encoding: .utf8); say(.success, "Metin \"\(url.lastPathComponent)\" olarak kaydedildi.") }
        catch { fail(error) }
    }

    /// Diğer biçimlere (Word, PowerPoint …) dönüştürme kaydedilmiş dosya üzerinde çalışır.
    func convertSavedCopy(_ format: String) {
        if copy.isDirty || copy.wasEncrypted {
            say(.warning, copy.wasEncrypted
                ? "Şifreli kaynak dönüştürülemez. Önce şifresiz bir kopya kaydedip onu dönüştürün."
                : "Kaydedilmemiş değişiklikler var. Dönüştürme kaydedilmiş dosya üzerinde yapılır; önce \"Kaydet…\" ile kaydedin.")
            return
        }
        Converter.shared.convert([copy.sourceURL], to: format)
        say(.info, "\(format.uppercased()) dönüştürmesi başladı; sonuç kaynak dosyanın yanına kaydedilecek. Durum menü çubuğunda görünür.")
    }

    func printDocument() {
        guard let view = pdfView else { return }
        view.print(with: NSPrintInfo.shared, autoRotate: true)
    }

    // MARK: Kaydetme ve kapatma

    @Published var savePassword = ""
    @Published var encryptOnSave = false

    func prepareSave() {
        encryptOnSave = copy.wasEncrypted
        savePassword = copy.sourcePassword ?? ""
        showSaveSheet = true
    }

    /// Kayıt paneli; kaynak dosyanın üzerine varsayılan olarak yazılmaz.
    @discardableResult
    func save() -> Bool {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.directoryURL = copy.sourceURL.deletingLastPathComponent()
        panel.nameFieldStringValue = copy.sourceURL.deletingPathExtension().lastPathComponent + " - Düzenlendi.pdf"
        panel.message = "Düzenlenmiş PDF'i yeni bir dosya olarak kaydedin. Orijinal dosya değişmez."
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        if url.standardizedFileURL == copy.sourceURL.standardizedFileURL {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Orijinal dosyanın üzerine yazılsın mı?"
            alert.informativeText = "\"\(url.lastPathComponent)\" düzenlenmiş haliyle değiştirilecek. Orijinali korumak için farklı bir ad seçin."
            alert.addButton(withTitle: "Vazgeç")
            alert.addButton(withTitle: "Üzerine yaz")
            guard alert.runModal() == .alertSecondButtonReturn else { return false }
        }
        do {
            try copy.write(to: url, password: encryptOnSave ? savePassword : nil)
            copy.markSaved()
            showSaveSheet = false
            objectWillChange.send()
            say(.success, "Kaydedildi: \(url.lastPathComponent)" + (encryptOnSave ? " (şifreli)" : ""))
            if AppSettings.shared.revealOutputs { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            return true
        } catch {
            fail(error)
            return false
        }
    }

    /// Pencere kapatılmadan önce: kaydedilmemiş değişiklik varsa sor.
    func confirmClose() -> Bool {
        if let busy { busy.token.raise() }
        guard copy.isDirty else { return true }
        let alert = NSAlert()
        alert.messageText = "\"\(copy.sourceURL.lastPathComponent)\" üzerindeki değişiklikler kaydedilsin mi?"
        alert.informativeText = "Kaydetmezseniz yaptığınız düzenlemeler kaybolur. Orijinal dosya her durumda değişmez."
        alert.addButton(withTitle: "Kaydet…")
        alert.addButton(withTitle: "Vazgeç")
        alert.addButton(withTitle: "Kaydetmeden kapat")
        switch alert.runModal() {
        case .alertFirstButtonReturn: prepareSave(); return false
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }
}

// MARK: - Renk dönüşümleri

extension Color {
    var pdfColor: PDFColor {
        let c = NSColor(self).usingColorSpace(.sRGB) ?? .black
        return PDFColor(red: Double(c.redComponent), green: Double(c.greenComponent), blue: Double(c.blueComponent), alpha: Double(c.alphaComponent))
    }
}

extension PDFColor {
    var rgba255: [Int] { [red, green, blue, alpha].map { Int(($0 * 255).rounded()) } }
}
