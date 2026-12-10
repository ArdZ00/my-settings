import Foundation
import CoreGraphics
import CPDFium

/// PDFium'a erişimin tek kapısı. PDFium iş parçacığı güvenli değildir; tüm çağrılar
/// tek bir kilit altında yapılır.
public enum PDFium {
    private static let lock = NSRecursiveLock()
    private static var initialized = false

    @discardableResult
    public static func sync<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }
        if !initialized {
            FPDF_InitLibrary()
            initialized = true
        }
        return try body()
    }

    // FPDF_SaveAsCopy çıktısı (kilit altında tek yazıcı olduğu için paylaşılan tampon güvenli).
    fileprivate static var writeBuffer = Data()
}

public enum PDFEditError: LocalizedError, Equatable {
    case cannotOpen
    case passwordRequired
    case wrongPassword
    case cannotSave
    case pageOutOfRange(Int)
    case objectNotFound
    case fontUnavailable(String)
    case redactionVerificationFailed(page: Int)
    case cancelled
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .cannotOpen: "PDF açılamadı; dosya bozuk ya da PDF değil."
        case .passwordRequired: "Bu PDF şifreli. Devam etmek için şifresini girin."
        case .wrongPassword: "Şifre yanlış."
        case .cannotSave: "PDF kaydedilemedi."
        case .pageOutOfRange(let i): "Sayfa \(i + 1) bulunamadı."
        case .objectNotFound: "Seçilen öğe sayfada bulunamadı. Sayfa değişmiş olabilir; yeniden seçin."
        case .fontUnavailable(let name): "Yazı tipi yüklenemedi: \(name)"
        case .redactionVerificationFailed(let p): "Sayfa \(p + 1): karartma doğrulanamadı, bölgede hâlâ metin var. İşlem uygulanmadı."
        case .cancelled: "İşlem iptal edildi."
        case .failed(let message): message
        }
    }
}

/// Bellekteki bir PDF'in PDFium kopyası. Değişiklikler `save()` ile yeni veri olarak alınır;
/// kaynak dosyaya asla yazılmaz.
public final class PDFiumDocument {
    let handle: FPDF_DOCUMENT
    private let buffer: UnsafeMutableRawPointer
    private var fonts: [String: FPDF_FONT] = [:]

    public init(data original: Data, password: String? = nil) throws {
        // Aynı adlı yazı tipi alt kümelerini ayır (bkz. PDFFontNameFix); şifreli belgelerde yapılamaz.
        var data = original
        if password == nil {
            let fixed = PDFFontNameFix.apply(original)
            if fixed.count != original.count {
                let ok: Bool = fixed.withUnsafeBytes { raw in
                    PDFium.sync {
                        guard let d = FPDF_LoadMemDocument64(raw.baseAddress, fixed.count, nil) else { return false }
                        defer { FPDF_CloseDocument(d) }
                        return FPDF_GetPageCount(d) > 0
                    }
                }
                if ok { data = fixed }
            }
        }
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: max(1, data.count), alignment: 16)
        data.copyBytes(to: buffer.assumingMemoryBound(to: UInt8.self), count: data.count)
        let handle: FPDF_DOCUMENT? = PDFium.sync {
            FPDF_LoadMemDocument64(buffer, data.count, password)
        }
        guard let handle else {
            buffer.deallocate()
            let code = PDFium.sync { FPDF_GetLastError() }
            if code == UInt(FPDF_ERR_PASSWORD) {
                throw (password?.isEmpty ?? true) ? PDFEditError.passwordRequired : PDFEditError.wrongPassword
            }
            throw PDFEditError.cannotOpen
        }
        self.handle = handle
        self.buffer = buffer
    }

    public convenience init(url: URL, password: String? = nil) throws {
        try self.init(data: Data(contentsOf: url), password: password)
    }

    deinit {
        PDFium.sync {
            FPDF_CloseDocument(handle)
        }
        buffer.deallocate()
    }

    public var pageCount: Int { PDFium.sync { Int(FPDF_GetPageCount(handle)) } }

    /// Şifreli belge mi (açıldıysa şifre verilmiştir)?
    public var isEncrypted: Bool { PDFium.sync { FPDF_GetSecurityHandlerRevision(handle) >= 0 } }

    public func pageSize(_ index: Int) -> CGSize {
        PDFium.sync {
            var size = FS_SIZEF(width: 0, height: 0)
            _ = FPDF_GetPageSizeByIndexF(handle, Int32(index), &size)
            return CGSize(width: CGFloat(size.width), height: CGFloat(size.height))
        }
    }

    /// Belgeyi yeni PDF verisi olarak yazar. `removeSecurity` şifreyi kaldırır
    /// (belge doğru şifreyle açılmış olmalıdır).
    public func save(removeSecurity: Bool = false) throws -> Data {
        try PDFium.sync {
            PDFium.writeBuffer = Data()
            var writer = FPDF_FILEWRITE()
            writer.version = 1
            writer.WriteBlock = { _, data, size in
                guard let data else { return 0 }
                PDFium.writeBuffer.append(data.assumingMemoryBound(to: UInt8.self), count: Int(size))
                return 1
            }
            let flags = FPDF_DWORD(FPDF_NO_INCREMENTAL) | (removeSecurity ? FPDF_DWORD(FPDF_REMOVE_SECURITY) : 0)
            guard FPDF_SaveAsCopy(handle, &writer, flags) != 0 else { throw PDFEditError.cannotSave }
            defer { PDFium.writeBuffer = Data() }
            return PDFium.writeBuffer
        }
    }

    /// Sayfayı aç, kullan, kapat. İçerik değiştiyse `generate` ile içerik akışı yeniden yazılır.
    func withPage<T>(_ index: Int, generate: Bool = false, _ body: (FPDF_PAGE) throws -> T) throws -> T {
        try PDFium.sync {
            let page = try page(index)
            defer { FPDF_ClosePage(page) }
            let result = try body(page)
            if generate, FPDFPage_GenerateContent(page) == 0 { throw PDFEditError.cannotSave }
            return result
        }
    }

    private func page(_ index: Int) throws -> FPDF_PAGE {
        guard index >= 0, index < Int(FPDF_GetPageCount(handle)), let page = FPDF_LoadPage(handle, Int32(index)) else {
            throw PDFEditError.pageOutOfRange(index)
        }
        return page
    }

    /// TrueType yazı tipini (gömülü, Unicode/CID) belgeye yükler; aynı dosya bir kez yüklenir.
    func font(_ face: PDFFontFace) throws -> FPDF_FONT {
        if let cached = fonts[face.path] { return cached }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: face.path)) else {
            throw PDFEditError.fontUnavailable(face.name)
        }
        let font: FPDF_FONT? = data.withUnsafeBytes { raw in
            PDFium.sync {
                FPDFText_LoadFont(handle, raw.bindMemory(to: UInt8.self).baseAddress, UInt32(data.count),
                                  Int32(FPDF_FONT_TRUETYPE), 1)
            }
        }
        guard let font else { throw PDFEditError.fontUnavailable(face.name) }
        fonts[face.path] = font
        return font
    }
}

// MARK: - Küçük yardımcılar

extension String {
    /// PDFium'un beklediği sıfır sonlu UTF-16 dizisi.
    var pdfWide: [UInt16] { Array(utf16) + [0] }
}

func readUTF16(_ fetch: (UnsafeMutablePointer<UInt16>?, UInt) -> UInt) -> String {
    let bytes = fetch(nil, 0)
    guard bytes > 2 else { return "" }
    var buffer = [UInt16](repeating: 0, count: Int(bytes) / 2)
    _ = buffer.withUnsafeMutableBufferPointer { fetch($0.baseAddress, bytes) }
    if buffer.last == 0 { buffer.removeLast() }
    return String(decoding: buffer, as: UTF16.self)
}

func objectBounds(_ object: FPDF_PAGEOBJECT) -> CGRect? {
    var l: Float = 0, b: Float = 0, r: Float = 0, t: Float = 0
    guard FPDFPageObj_GetBounds(object, &l, &b, &r, &t) != 0 else { return nil }
    return CGRect(x: CGFloat(l), y: CGFloat(b), width: CGFloat(r - l), height: CGFloat(t - b))
}

func objectMatrix(_ object: FPDF_PAGEOBJECT) -> FS_MATRIX {
    var m = FS_MATRIX(a: 1, b: 0, c: 0, d: 1, e: 0, f: 0)
    _ = FPDFPageObj_GetMatrix(object, &m)
    return m
}

struct RGBA: Equatable, Sendable {
    var r: UInt32, g: UInt32, b: UInt32, a: UInt32
    static let black = RGBA(r: 0, g: 0, b: 0, a: 255)
}

func fillColor(_ object: FPDF_PAGEOBJECT) -> RGBA {
    var c = RGBA.black
    _ = FPDFPageObj_GetFillColor(object, &c.r, &c.g, &c.b, &c.a)
    return c
}
