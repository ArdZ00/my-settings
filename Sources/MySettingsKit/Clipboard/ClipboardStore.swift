import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Panodan okunan içerik (henüz geçmişe yazılmamış).
public struct ClipContent: Sendable {
    public var kind: ClipItem.Kind
    public var text: String?
    public var rtf: Data?
    public var png: Data?
    public var imageWidth: Int?
    public var imageHeight: Int?
    public var files: [String]?

    public var digest: String {
        switch kind {
        case .text: return ClipItem.digest([Data("t".utf8), Data((text ?? "").utf8)])
        case .image: return ClipItem.digest([Data("i".utf8), png ?? Data()])
        case .files: return ClipItem.digest([Data("f".utf8), Data((files ?? []).joined(separator: "\n").utf8)])
        }
    }
}

/// Pano okuma/yazma (NSPasteboard).
public enum ClipboardIO {
    public static let maxTextLength = 2_000_000
    public static let maxRTFBytes = 512_000
    public static let maxImageBytes = 40_000_000

    /// Önce dosyalar, sonra metin, sonra görsel. Yalnızca bağlantıdan ibaret metnin yanında görsel varsa görsel seçilir
    /// (tarayıcıdan "Görseli kopyala").
    public static func read(_ board: NSPasteboard, includeImages: Bool) -> (ClipContent?, ClipboardPrivacy.Reason?) {
        let types = board.types ?? []
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            return (ClipContent(kind: .files, files: urls.map(\.path)), nil)
        }
        let string = board.string(forType: .string)
        let imageType = [NSPasteboard.PasteboardType.png, .tiff].first { types.contains($0) }
        let onlyURL = string.map { !$0.contains(where: \.isWhitespace) && ($0.hasPrefix("http://") || $0.hasPrefix("https://")) } ?? true
        if let string, !string.isEmpty, !(imageType != nil && onlyURL && includeImages) {
            guard string.count <= maxTextLength else { return (nil, .tooLarge) }
            var rtf = board.data(forType: .rtf)
            if (rtf?.count ?? 0) > maxRTFBytes { rtf = nil }
            return (ClipContent(kind: .text, text: string, rtf: rtf), nil)
        }
        if includeImages, let imageType, let data = board.data(forType: imageType) {
            guard data.count <= maxImageBytes else { return (nil, .tooLarge) }
            guard let (png, w, h) = pngData(data, alreadyPNG: imageType == .png) else { return (nil, .empty) }
            return (ClipContent(kind: .image, png: png, imageWidth: w, imageHeight: h), nil)
        }
        return (nil, .empty)
    }

    static func pngData(_ data: Data, alreadyPNG: Bool) -> (Data, Int, Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        if alreadyPNG { return (data, image.width, image.height) }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return (out as Data, image.width, image.height)
    }

    /// Kaydı panoya yazar. Görsel için `imageURL` gerekir.
    @discardableResult
    public static func write(_ item: ClipItem, imageURL: URL?, to board: NSPasteboard, plainText: Bool = false) -> Bool {
        board.clearContents()
        switch item.kind {
        case .text:
            guard let text = item.text else { return false }
            if !plainText, let rtf = item.rtf {
                board.declareTypes([.rtf, .string], owner: nil)
                board.setData(rtf, forType: .rtf)
            }
            return board.setString(text, forType: .string)
        case .image:
            guard let url = imageURL, let png = try? Data(contentsOf: url) else { return false }
            board.declareTypes([.png, .tiff], owner: nil)
            board.setData(png, forType: .png)
            if let tiff = NSImage(data: png)?.tiffRepresentation { board.setData(tiff, forType: .tiff) }
            return true
        case .files:
            let urls = (item.files ?? []).map { URL(fileURLWithPath: $0) as NSURL }
            return !urls.isEmpty && board.writeObjects(urls)
        }
    }
}

/// Geçmişin diskteki yeri: ~/Library/Application Support/My Settings/Clipboard (yalnızca bu kullanıcı okuyabilir,
/// Time Machine yedeğine girmez). Hiçbir şey ağa gönderilmez.
public final class ClipboardStore: @unchecked Sendable {
    public let folder: URL
    public var images: URL { folder.appendingPathComponent("Images", isDirectory: true) }
    var index: URL { folder.appendingPathComponent("history.json") }
    private let lock = NSLock()

    public static var defaultFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("My Settings/Clipboard", isDirectory: true)
    }

    public init(folder: URL = ClipboardStore.defaultFolder) {
        self.folder = folder
    }

    private func prepare() throws {
        let fm = FileManager.default
        for dir in [folder, images] where !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var f = folder
        try? f.setResourceValues(values)
    }

    public func load(limit: Int) -> ClipboardHistory {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? Data(contentsOf: index),
              var history = try? JSONDecoder().decode(ClipboardHistory.self, from: data) else { return ClipboardHistory(limit: limit) }
        // Dosyası kaybolmuş görsel kayıtlarını at.
        for item in history.items where item.kind == .image {
            if item.imageFile.map({ !FileManager.default.fileExists(atPath: images.appendingPathComponent($0).path) }) ?? true {
                history.remove(item.id)
            }
        }
        _ = history.setLimit(limit)
        return history
    }

    public func save(_ history: ClipboardHistory) throws {
        lock.lock(); defer { lock.unlock() }
        try prepare()
        let data = try JSONEncoder().encode(history)
        try data.write(to: index, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: index.path)
    }

    /// İçerikten kayıt üretir; görseli özet adıyla diske yazar.
    public func makeItem(_ content: ClipContent, sourceApp: String?, sourceBundleID: String?) throws -> ClipItem {
        let digest = content.digest
        var file: String?
        if content.kind == .image, let png = content.png {
            lock.lock(); defer { lock.unlock() }
            try prepare()
            let name = digest + ".png"
            let url = images.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: url.path) {
                try png.write(to: url, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            }
            file = name
        }
        return ClipItem(kind: content.kind, text: content.text, rtf: content.rtf, imageFile: file,
                        imageWidth: content.imageWidth, imageHeight: content.imageHeight, files: content.files,
                        sourceApp: sourceApp, sourceBundleID: sourceBundleID, digest: digest)
    }

    public func imageURL(_ item: ClipItem) -> URL? { item.imageFile.map { images.appendingPathComponent($0) } }

    /// Çıkarılan kayıtların görsel dosyalarını siler (hâlâ kullanılan dosyaya dokunmaz).
    public func deleteFiles(of removed: [ClipItem], keeping history: ClipboardHistory) {
        let used = Set(history.items.compactMap(\.imageFile))
        for name in removed.compactMap(\.imageFile) where !used.contains(name) {
            try? FileManager.default.removeItem(at: images.appendingPathComponent(name))
        }
    }

    /// Tüm geçmişi ve görselleri diskten siler.
    public func wipe() {
        lock.lock(); defer { lock.unlock() }
        try? FileManager.default.removeItem(at: index)
        try? FileManager.default.removeItem(at: images)
    }

    /// Diskte kapladığı alan (bayt).
    public func diskUsage() -> Int64 {
        let urls = [index] + ((try? FileManager.default.contentsOfDirectory(at: images, includingPropertiesForKeys: [.fileSizeKey])) ?? [])
        return urls.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }
}
