import Foundation

/// Dönüştürme altyapısının kullanıcıya gösterilebilir hataları (Türkçe).
public enum ConversionError: LocalizedError, Equatable, Sendable {
    /// Girdi dosyası okunamadı ya da işleme uygun değil.
    case badInput(String)
    /// İstenen dönüşüm bu dosya için desteklenmiyor.
    case notSupported(String)
    /// İşlem başladı ama tamamlanamadı.
    case failed(String)
    /// Kullanıcı işlemi iptal etti.
    case cancelled
    /// Gereken harici araç (ffmpeg, LibreOffice …) bulunamadı.
    case toolMissing(String)

    public var errorDescription: String? {
        switch self {
        case .badInput(let message), .notSupported(let message), .failed(let message):
            return message
        case .cancelled:
            return "İşlem iptal edildi."
        case .toolMissing(let tool):
            return "Gereken bileşen kurulu değil: \(tool). Ayarlar ▸ Dönüştürme ▸ Bileşenler bölümünden indirebilirsiniz."
        }
    }
}

/// İş parçacıkları arasında paylaşılan iptal işareti. Uzun işlemler aralıklarla
/// `throwIfCancelled()` çağırır; çalışan harici süreçler işaret görülünce durdurulur.
public final class CancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false
    private var handlers: [@Sendable () -> Void] = []

    public init() {}

    public var isRaised: Bool {
        lock.lock(); defer { lock.unlock() }
        return raised
    }

    /// İşareti kaldırır ve kayıtlı iptal işleyicilerini bir kez çalıştırır.
    public func raise() {
        lock.lock()
        guard !raised else { lock.unlock(); return }
        raised = true
        let pending = handlers
        handlers.removeAll()
        lock.unlock()
        pending.forEach { $0() }
    }

    /// İşaret kalkınca çağrılacak işi kaydeder; zaten kalkmışsa hemen çağırır.
    public func onRaise(_ handler: @escaping @Sendable () -> Void) {
        lock.lock()
        if raised { lock.unlock(); handler(); return }
        handlers.append(handler)
        lock.unlock()
    }

    public func throwIfCancelled() throws {
        if isRaised { throw ConversionError.cancelled }
    }
}

/// İlerleme bildirimi: `fraction` 0…1 arasıdır, ölçülemiyorsa nil.
public typealias ProgressReport = @Sendable (_ fraction: Double?, _ message: String) -> Void
