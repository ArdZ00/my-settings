import Foundation

/// Toplu yeniden adlandırma kuralları. Sıra: bul/değiştir → numara → tarih → uzantı.
public struct RenameRules: Equatable, Sendable {
    public enum Position: String, CaseIterable, Sendable { case prefix, suffix }
    public enum DateSource: String, CaseIterable, Sendable { case now, created, modified }

    // Bul ve değiştir
    public var find = ""
    public var replace = ""
    public var caseSensitive = false

    // Numara
    public var numbering = false
    public var numberStart = 1
    public var numberStep = 1
    public var numberDigits = 2
    public var numberPosition: Position = .suffix
    public var numberSeparator = " "

    // Tarih ve saat
    public var dateStamp = false
    public var dateSource: DateSource = .modified
    public var dateFormat = "yyyy-MM-dd HH.mm"
    public var datePosition: Position = .prefix
    public var dateSeparator = " "

    // Uzantı (boş = değiştirme). Yalnızca adı değiştirir, dosyayı dönüştürmez.
    public var changeExtension = false
    public var newExtension = ""

    public init() {}
}

public struct RenameItem: Identifiable, Equatable, Sendable {
    public enum Problem: Equatable, Sendable {
        case emptyName, invalidCharacters, tooLong, duplicateInBatch, existsOnDisk
        public var message: String {
            switch self {
            case .emptyName: return "Ad boş olamaz"
            case .invalidCharacters: return "\"/\" veya \":\" içeremez"
            case .tooLong: return "Ad çok uzun"
            case .duplicateInBatch: return "Listede aynı ad iki kez var"
            case .existsOnDisk: return "Bu adda bir dosya zaten var"
            }
        }
    }
    public var id: URL { source }
    public let source: URL
    public let newName: String
    public let problem: Problem?
    public var destination: URL { source.deletingLastPathComponent().appendingPathComponent(newName) }
    public var isUnchanged: Bool { newName == source.lastPathComponent }
}

/// Gerçekleştirilen bir yeniden adlandırma; geri almak için saklanır.
public struct RenameOperation: Equatable, Sendable {
    public let from: URL
    public let to: URL
}

public enum BatchRenameError: LocalizedError {
    case hasProblems(Int)
    case failed(String, underlying: String)
    public var errorDescription: String? {
        switch self {
        case .hasProblems(let count): return "\(count) dosyada sorun var; önce düzeltin."
        case .failed(let name, let underlying): return "\"\(name)\" yeniden adlandırılamadı: \(underlying). Yapılan değişiklikler geri alındı."
        }
    }
}

public enum BatchRenamer {
    /// Dosyalar verilen sırayla numaralandırılır.
    public static func plan(_ urls: [URL], rules: RenameRules, now: Date = Date(),
                            fileManager: FileManager = .default) -> [RenameItem] {
        let names = urls.enumerated().map { index, url in
            newName(for: url, index: index, rules: rules, now: now, fileManager: fileManager)
        }
        // APFS varsayılan olarak büyük/küçük harf duyarsızdır: "A.jpg" ile "a.jpg" çakışır.
        func key(_ url: URL, _ name: String) -> String {
            url.deletingLastPathComponent().appendingPathComponent(name).path
                .precomposedStringWithCanonicalMapping.lowercased()
        }
        var counts: [String: Int] = [:]
        for (url, name) in zip(urls, names) { counts[key(url, name), default: 0] += 1 }
        let sources = Set(urls.map { key($0, $0.lastPathComponent) })

        return zip(urls, names).map { url, name in
            let problem: RenameItem.Problem?
            if name.trimmingCharacters(in: .whitespaces).isEmpty || name.hasPrefix(".") && name.count <= 1 {
                problem = .emptyName
            } else if name.contains("/") || name.contains(":") {
                problem = .invalidCharacters
            } else if name.decomposedStringWithCanonicalMapping.utf16.count > 255 {
                problem = .tooLong
            } else if counts[key(url, name), default: 0] > 1 {
                problem = .duplicateInBatch
            } else if name != url.lastPathComponent,
                      !sources.contains(key(url, name)),
                      fileManager.fileExists(atPath: url.deletingLastPathComponent().appendingPathComponent(name).path) {
                // Listedeki başka bir dosyanın eski adı serbest kalacağı için çakışma sayılmaz.
                problem = .existsOnDisk
            } else {
                problem = nil
            }
            return RenameItem(source: url, newName: name, problem: problem)
        }
    }

    static func newName(for url: URL, index: Int, rules: RenameRules, now: Date, fileManager: FileManager) -> String {
        let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        let ext = isDirectory ? "" : url.pathExtension
        var base = ext.isEmpty ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent

        if !rules.find.isEmpty {
            let options: String.CompareOptions = rules.caseSensitive ? [] : [.caseInsensitive]
            base = base.replacingOccurrences(of: rules.find, with: rules.replace, options: options,
                                             range: base.startIndex..<base.endIndex)
        }
        if rules.numbering {
            let value = rules.numberStart + index * rules.numberStep
            let digits = max(1, min(10, rules.numberDigits))
            let number = value < 0 ? String(value) : String(repeating: "0", count: max(0, digits - String(value).count)) + String(value)
            base = rules.numberPosition == .prefix ? number + rules.numberSeparator + base : base + rules.numberSeparator + number
        }
        if rules.dateStamp {
            let date: Date
            switch rules.dateSource {
            case .now: date = now
            case .created: date = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? now
            case .modified: date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? now
            }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "tr_TR")
            formatter.dateFormat = rules.dateFormat.isEmpty ? "yyyy-MM-dd" : rules.dateFormat
            let stamp = formatter.string(from: date)
            base = rules.datePosition == .prefix ? stamp + rules.dateSeparator + base : base + rules.dateSeparator + stamp
        }
        var finalExt = ext
        if rules.changeExtension, !isDirectory {
            finalExt = rules.newExtension.trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespaces))
        }
        return finalExt.isEmpty ? base : base + "." + finalExt
    }

    /// Önce her dosyayı geçici bir ada, sonra hedef ada taşır; böylece A↔B takası da çalışır.
    /// Bir hata olursa o ana kadar yapılanlar geri alınır.
    @discardableResult
    public static func apply(_ items: [RenameItem], fileManager: FileManager = .default) throws -> [RenameOperation] {
        let problems = items.filter { $0.problem != nil }.count
        guard problems == 0 else { throw BatchRenameError.hasProblems(problems) }
        let pending = items.filter { !$0.isUnchanged }

        var staged: [(item: RenameItem, temporary: URL)] = []
        var done: [RenameOperation] = []
        func rollBack() {
            for operation in done.reversed() { try? fileManager.moveItem(at: operation.to, to: operation.from) }
            for entry in staged { try? fileManager.moveItem(at: entry.temporary, to: entry.item.source) }
        }
        do {
            for item in pending {
                let temporary = item.source.deletingLastPathComponent()
                    .appendingPathComponent(".mysettings-rename-\(UUID().uuidString)")
                try fileManager.moveItem(at: item.source, to: temporary)
                staged.append((item, temporary))
            }
            while let entry = staged.first {
                try fileManager.moveItem(at: entry.temporary, to: entry.item.destination)
                staged.removeFirst()
                done.append(RenameOperation(from: entry.item.source, to: entry.item.destination))
            }
        } catch {
            let name = staged.first?.item.source.lastPathComponent ?? pending.first?.source.lastPathComponent ?? ""
            rollBack()
            throw BatchRenameError.failed(name, underlying: error.localizedDescription)
        }
        return done
    }

    /// `apply` sonucunu geri alır (yine iki aşamalı).
    public static func undo(_ operations: [RenameOperation], fileManager: FileManager = .default) throws {
        let reversed = operations.map { op in
            RenameItem(source: op.to, newName: op.from.lastPathComponent, problem: nil)
        }
        try apply(reversed, fileManager: fileManager)
    }
}
