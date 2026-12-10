import Foundation
import PDFKit
import CPDFium

/// Düzenlenen PDF'in bellekteki çalışma kopyası. Kaynak dosyaya hiçbir zaman yazmaz.
/// Her değişiklik bir anlık görüntü olarak geçmişe eklenir: geri al / yinele her işlemi kapsar
/// (PDFium içerik düzenlemeleri, PDFKit açıklamaları, sayfa işlemleri).
public final class PDFWorkingCopy {
    public struct Snapshot {
        public let data: Data
        public let label: String
    }

    public let sourceURL: URL
    /// Kaynak şifreliydi (çalışma kopyası şifresiz tutulur; kaydederken yeniden şifrelenebilir).
    public let wasEncrypted: Bool
    public let sourcePassword: String?
    public private(set) var document: PDFDocument
    public private(set) var revision = 0

    private var history: [Snapshot]
    private var position = 0
    private var savedPosition: Int? = 0
    /// Geçmişin bellekte tutabileceği en fazla bayt (en eski adımlar atılır).
    public var memoryBudget = 600 * 1024 * 1024
    public var maxSteps = 60

    // MARK: Açma

    /// Şifreliyse `password` gerekir (yanlışsa PDFEditError.wrongPassword).
    public convenience init(url: URL, password: String? = nil) throws {
        let data = try Data(contentsOf: url)
        try self.init(data: data, sourceURL: url, password: password)
    }

    public init(data: Data, sourceURL: URL, password: String? = nil) throws {
        guard let probe = PDFDocument(data: data) else { throw PDFEditError.cannotOpen }
        var working = data
        if probe.isEncrypted {
            // Şifre yalnızca sahibinin bildiği şifreyle kaldırılır; PDFium yanlış şifrede açmaz.
            let doc = try PDFiumDocument(data: data, password: password)
            working = try doc.save(removeSecurity: true)
            wasEncrypted = true
            sourcePassword = password
        } else {
            wasEncrypted = false
            sourcePassword = nil
        }
        // macOS PDF'lerinde aynı adlı yazı tipi alt kümelerini ayır (görünüm değişmez).
        working = PDFFontNameFix.apply(working)
        guard let document = PDFDocument(data: working) else { throw PDFEditError.cannotOpen }
        self.sourceURL = sourceURL
        self.document = document
        self.history = [Snapshot(data: working, label: "Açıldı")]
    }

    // MARK: Geçmiş

    public var data: Data { history[position].data }
    public var canUndo: Bool { position > 0 }
    public var canRedo: Bool { position < history.count - 1 }
    public var undoLabel: String? { canUndo ? history[position].label : nil }
    public var redoLabel: String? { canRedo ? history[position + 1].label : nil }
    public var isDirty: Bool { savedPosition != position }
    /// Açılıştan bu yana yapılan (geri alınmamış) değişiklikler.
    public var changes: [String] { history[1...position].map(\.label) }

    public func undo() {
        guard canUndo else { return }
        position -= 1
        reload()
    }

    public func redo() {
        guard canRedo else { return }
        position += 1
        reload()
    }

    public func markSaved() { savedPosition = position }

    /// `document` üzerinde PDFKit ile yapılmış bir değişikliği kaydeder (belge yeniden yüklenmez).
    public func commitDocumentChange(_ label: String) {
        guard let data = document.dataRepresentation() else { return }
        push(data, label: label, reload: false)
    }

    /// PDFium ile içerik düzenlemesi: güncel veriden açılır, değiştirilir, yeni veri kaydedilir.
    @discardableResult
    public func edit<T>(_ label: String, _ body: (PDFiumDocument) throws -> T) throws -> T {
        let doc = try PDFiumDocument(data: data)
        let result = try body(doc)
        push(try doc.save(), label: label, reload: true)
        return result
    }

    /// Arka planda üretilmiş yeni veriyi kaydeder (OCR, sıkıştırma …).
    public func commit(_ data: Data, label: String) {
        push(data, label: label, reload: true)
    }

    private func push(_ data: Data, label: String, reload shouldReload: Bool) {
        history.removeSubrange((position + 1)...)
        if let saved = savedPosition, saved > position { savedPosition = nil }
        history.append(Snapshot(data: data, label: label))
        position += 1
        trim()
        if shouldReload { reload() } else { revision += 1 }
    }

    private func trim() {
        var total = history.reduce(0) { $0 + $1.data.count }
        while history.count > 2, (history.count > maxSteps || total > memoryBudget), position > 1 {
            total -= history[0].data.count
            history.removeFirst()
            position -= 1
            savedPosition = savedPosition.flatMap { $0 > 0 ? $0 - 1 : nil }
        }
    }

    private func reload() {
        if let doc = PDFDocument(data: data) { document = doc }
        revision += 1
    }

    // MARK: Sayfa işlemleri (PDFKit)

    public var pageCount: Int { document.pageCount }

    public func rotate(_ pages: [Int], by degrees: Int) {
        for i in pages { document.page(at: i).map { $0.rotation = (($0.rotation + degrees) % 360 + 360) % 360 } }
        commitDocumentChange(degrees > 0 ? "Sayfayı sağa döndür" : "Sayfayı sola döndür")
    }

    public func deletePages(_ pages: [Int]) throws {
        let set = Set(pages).filter { $0 >= 0 && $0 < pageCount }
        guard !set.isEmpty else { return }
        guard set.count < pageCount else { throw PDFEditError.failed("Tüm sayfalar silinemez; en az bir sayfa kalmalı.") }
        for i in set.sorted(by: >) { document.removePage(at: i) }
        commitDocumentChange(set.count == 1 ? "Sayfayı sil" : "\(set.count) sayfayı sil")
    }

    /// `source` sıralarındaki sayfaları `destination` önüne taşır (SwiftUI onMove ile aynı anlam).
    public func movePages(_ source: IndexSet, to destination: Int) {
        var pages = (0..<pageCount).compactMap { document.page(at: $0) }
        let moving = source.map { pages[$0] }
        let before = source.filter { $0 < destination }.count
        for i in source.sorted(by: >) { pages.remove(at: i) }
        pages.insert(contentsOf: moving, at: max(0, min(pages.count, destination - before)))
        for i in stride(from: pageCount - 1, through: 0, by: -1) { document.removePage(at: i) }
        for (i, page) in pages.enumerated() { document.insert(page, at: i) }
        commitDocumentChange("Sayfa sırasını değiştir")
    }

    public func duplicatePages(_ pages: [Int]) {
        for i in pages.sorted(by: >) {
            guard let copy = document.page(at: i)?.copy() as? PDFPage else { continue }
            document.insert(copy, at: i + 1)
        }
        commitDocumentChange("Sayfayı çoğalt")
    }

    public func insertBlankPage(after index: Int) {
        let page = PDFPage()
        let reference = document.page(at: max(0, min(index, pageCount - 1)))
        page.setBounds(reference?.bounds(for: .mediaBox) ?? CGRect(x: 0, y: 0, width: 595, height: 842), for: .mediaBox)
        document.insert(page, at: min(index + 1, pageCount))
        commitDocumentChange("Boş sayfa ekle")
    }

    /// PDF ya da görsel dosyasından sayfa ekler.
    public func insertPages(from url: URL, after index: Int, password: String? = nil) throws {
        var pages: [PDFPage] = []
        if let doc = PDFDocument(url: url) {
            if doc.isLocked, !(password.map { doc.unlock(withPassword: $0) } ?? false) { throw PDFEditError.passwordRequired }
            pages = (0..<doc.pageCount).compactMap { doc.page(at: $0)?.copy() as? PDFPage }
        } else if let image = NSImage(contentsOf: url), let page = PDFPage(image: image) {
            pages = [page]
        }
        guard !pages.isEmpty else { throw PDFEditError.failed("\(url.lastPathComponent) PDF ya da görsel olarak açılamadı.") }
        var at = min(index + 1, pageCount)
        for page in pages { document.insert(page, at: at); at += 1 }
        commitDocumentChange(pages.count == 1 ? "Sayfa ekle" : "\(pages.count) sayfa ekle")
    }

    /// Seçili sayfalardan yeni bir PDF (çalışma kopyası değişmez).
    public func extractPages(_ pages: [Int]) -> Data? {
        guard let source = PDFDocument(data: data) else { return nil }
        let out = PDFDocument()
        for (n, i) in pages.sorted().enumerated() {
            if let page = source.page(at: i) { out.insert(page, at: n) }
        }
        return out.dataRepresentation()
    }

    // MARK: Belge bilgileri

    public struct Metadata: Equatable {
        public var title = "", author = "", subject = "", keywords = "", creator = "", producer = ""
        public init() {}
    }

    public var metadata: Metadata {
        let a = document.documentAttributes ?? [:]
        var m = Metadata()
        m.title = a[PDFDocumentAttribute.titleAttribute] as? String ?? ""
        m.author = a[PDFDocumentAttribute.authorAttribute] as? String ?? ""
        m.subject = a[PDFDocumentAttribute.subjectAttribute] as? String ?? ""
        m.keywords = (a[PDFDocumentAttribute.keywordsAttribute] as? [String])?.joined(separator: ", ")
            ?? a[PDFDocumentAttribute.keywordsAttribute] as? String ?? ""
        m.creator = a[PDFDocumentAttribute.creatorAttribute] as? String ?? ""
        m.producer = a[PDFDocumentAttribute.producerAttribute] as? String ?? ""
        return m
    }

    public func setMetadata(_ m: Metadata, label: String = "Belge bilgilerini değiştir") {
        var a = document.documentAttributes ?? [:]
        func set(_ key: PDFDocumentAttribute, _ value: String) {
            if value.isEmpty { a.removeValue(forKey: key) } else { a[key] = value }
        }
        set(.titleAttribute, m.title); set(.authorAttribute, m.author); set(.subjectAttribute, m.subject)
        set(.creatorAttribute, m.creator); set(.producerAttribute, m.producer)
        let words = m.keywords.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if words.isEmpty { a.removeValue(forKey: PDFDocumentAttribute.keywordsAttribute) } else { a[PDFDocumentAttribute.keywordsAttribute] = words }
        document.documentAttributes = a
        commitDocumentChange(label)
    }

    // MARK: Kaydetme

    /// Çalışma kopyasını yazar. `password` verilirse PDF şifrelenir. Hedef seçimi (kaynağın
    /// üzerine yazmamak) çağıranın sorumluluğundadır.
    public func write(to url: URL, password: String? = nil) throws {
        if let password, !password.isEmpty {
            guard let doc = PDFDocument(data: data),
                  doc.write(to: url, withOptions: [.userPasswordOption: password, .ownerPasswordOption: password])
            else { throw PDFEditError.cannotSave }
        } else {
            try data.write(to: url, options: .atomic)
        }
    }
}

// MARK: - Düzleştirme

extension PDFiumDocument {
    /// Açıklamaları (vurgu, not, şekil, imza katmanı) sayfa içeriğine gömer.
    @discardableResult
    public func flattenAnnotations() throws -> Int {
        var flattened = 0
        for i in 0..<pageCount {
            try withPage(i) { page in
                if FPDFPage_Flatten(page, Int32(FLAT_NORMALDISPLAY)) == Int32(FLATTEN_SUCCESS) { flattened += 1 }
            }
        }
        return flattened
    }
}
