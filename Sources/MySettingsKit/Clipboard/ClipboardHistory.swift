import Foundation
import CryptoKit

/// Pano geçmişindeki tek kayıt. Görseller ayrı dosyada tutulur (`imageFile`).
public struct ClipItem: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case text, image, files }

    public var id = UUID()
    public var kind: Kind
    public var text: String?
    /// Biçimli metin (RTF), küçükse saklanır; yapıştırırken biçim korunur.
    public var rtf: Data?
    public var imageFile: String?
    public var imageWidth: Int?
    public var imageHeight: Int?
    public var files: [String]?
    public var date: Date
    public var pinned = false
    public var sourceApp: String?
    public var sourceBundleID: String?
    /// İçerik özeti (aynı içerik tekrar kopyalanınca yeni kayıt açılmaz).
    public var digest: String

    public init(kind: Kind, text: String? = nil, rtf: Data? = nil, imageFile: String? = nil, imageWidth: Int? = nil, imageHeight: Int? = nil,
                files: [String]? = nil, date: Date = Date(), sourceApp: String? = nil, sourceBundleID: String? = nil, digest: String) {
        self.kind = kind; self.text = text; self.rtf = rtf; self.imageFile = imageFile
        self.imageWidth = imageWidth; self.imageHeight = imageHeight; self.files = files
        self.date = date; self.sourceApp = sourceApp; self.sourceBundleID = sourceBundleID; self.digest = digest
    }

    /// Listede gösterilecek tek satır.
    public var title: String {
        switch kind {
        case .text:
            let t = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let firstLines = t.split(whereSeparator: \.isNewline).prefix(3).joined(separator: " ⏎ ")
            return String(firstLines.prefix(300))
        case .image:
            if let w = imageWidth, let h = imageHeight { return "Görsel \(w) × \(h)" }
            return "Görsel"
        case .files:
            let names = (files ?? []).map { URL(fileURLWithPath: $0).lastPathComponent }
            return names.count <= 3 ? names.joined(separator: ", ") : names.prefix(2).joined(separator: ", ") + " ve \(names.count - 2) dosya daha"
        }
    }

    /// Aramada bakılan metin.
    var searchable: String {
        [text ?? "", (files ?? []).joined(separator: " "), sourceApp ?? "", kind == .image ? "görsel resim image" : ""].joined(separator: " ")
    }

    public static func digest(_ parts: [Data]) -> String {
        var hasher = SHA256()
        for p in parts { hasher.update(data: withUnsafeBytes(of: p.count) { Data($0) }); hasher.update(data: p) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Geçmiş listesi: en yeni başta. Sabitlenenler sınıra sayılmaz ve otomatik silinmez.
public struct ClipboardHistory: Codable, Equatable, Sendable {
    public private(set) var items: [ClipItem] = []
    public var limit: Int

    public init(items: [ClipItem] = [], limit: Int = 100) {
        self.items = items
        self.limit = max(1, limit)
    }

    public var pinned: [ClipItem] { items.filter(\.pinned) }
    public var recent: [ClipItem] { items.filter { !$0.pinned } }

    /// Yeni kayıt ekler. Aynı içerik varsa en üste taşınır (sabitlemesi korunur).
    /// Dönüş: sınır aşıldığı için çıkarılan kayıtlar (görsel dosyaları silinmeli).
    /// Görsel dosyaları içerik özetiyle adlandırıldığından yinelenen içerik ikinci dosya oluşturmaz.
    @discardableResult
    public mutating func add(_ item: ClipItem) -> [ClipItem] {
        var item = item
        if let i = items.firstIndex(where: { $0.digest == item.digest }) {
            let old = items.remove(at: i)
            item.pinned = old.pinned
            item.id = old.id
        }
        items.insert(item, at: 0)
        return trim()
    }

    /// Sınırı uygular; çıkarılanları döndürür.
    @discardableResult
    public mutating func trim() -> [ClipItem] {
        var removed: [ClipItem] = []
        var unpinned = 0
        items = items.filter { item in
            if item.pinned { return true }
            unpinned += 1
            if unpinned > limit { removed.append(item); return false }
            return true
        }
        return removed
    }

    public mutating func setLimit(_ value: Int) -> [ClipItem] {
        limit = max(1, value)
        return trim()
    }

    public mutating func togglePin(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].pinned.toggle()
        if !items[i].pinned { _ = trim() }
    }

    @discardableResult
    public mutating func remove(_ id: UUID) -> ClipItem? {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return nil }
        return items.remove(at: i)
    }

    /// Kullanıldığında en üste taşır.
    public mutating func touch(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        var item = items.remove(at: i)
        item.date = Date()
        items.insert(item, at: 0)
    }

    /// Temizler; çıkarılanları döndürür.
    @discardableResult
    public mutating func clear(keepPinned: Bool) -> [ClipItem] {
        let removed = items.filter { !keepPinned || !$0.pinned }
        items = keepPinned ? items.filter(\.pinned) : []
        return removed
    }

    /// Büyük/küçük harf ve Türkçe aksan duyarsız; her kelime eşleşmeli.
    public func search(_ query: String) -> [ClipItem] {
        let words = Self.normalize(query).split(separator: " ").map(String.init)
        guard !words.isEmpty else { return items }
        return items.filter { item in
            let hay = Self.normalize(item.searchable)
            return words.allSatisfy { hay.contains($0) }
        }
    }

    static func normalize(_ s: String) -> String {
        // Dil bağımsız küçültme (I→i, İ→i̇), ardından ı→i ve aksanları at: "TOPLANTI" = "toplantı" = "Toplanti".
        s.lowercased().replacingOccurrences(of: "ı", with: "i")
            .folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}

/// Neyin geçmişe kaydedilmeyeceğine karar verir.
public enum ClipboardPrivacy {
    /// Şifre yöneticileri ve sistemler bu türleri "kaydetme" işareti olarak kullanır (nspasteboard.org).
    public static let concealedTypes: Set<String> = [
        "org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType",
        "com.agilebits.onepassword", "com.typeit4me.clipping", "de.petermaurer.TransientPasteboardType",
        "Pasteboard generator type", "net.antelle.keeweb",
    ]

    /// Varsayılan olarak hiç kaydedilmeyen uygulamalar (şifre yöneticileri, Anahtar Zinciri).
    public static let defaultIgnoredApps: [String] = [
        "com.apple.keychainaccess", "com.apple.Passwords", "com.1password.1password", "com.agilebits.onepassword7",
        "com.bitwarden.desktop", "in.sinew.Enpass-Desktop", "com.lastpass.LastPass", "org.keepassxc.keepassxc",
        "com.dashlane.dashlanephonefinal", "com.nordsec.nordpass",
    ]

    public enum Reason: Equatable, Sendable {
        case concealed, ignoredApp, secureInput, empty, tooLarge
    }

    /// `secureInput`: o an bir şifre alanı odakta mı (sistemde Güvenli Giriş açık mı)?
    public static func reasonToSkip(types: [String], sourceBundleID: String?, ignoredApps: Set<String>, secureInput: Bool) -> Reason? {
        if types.isEmpty { return .empty }
        if types.contains(where: concealedTypes.contains) { return .concealed }
        if let id = sourceBundleID, ignoredApps.contains(id) { return .ignoredApp }
        if secureInput { return .secureInput }
        return nil
    }
}
