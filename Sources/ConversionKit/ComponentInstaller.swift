import CryptoKit
import Foundation

/// İsteğe bağlı bileşenleri indirir, doğrular ve kurar.
///
/// Güvenlik ve sağlamlık kuralları:
/// - Yalnızca HTTPS; HTTPS olmayan bir yönlendirme reddedilir.
/// - Her dosya sabit SHA-256 değeriyle doğrulanır; uymazsa hiçbir şey kurulmaz.
/// - Her şey önce geçici bir klasörde hazırlanır; eksiksizse tek adımda yerine konur.
///   Yarım kalan bir kurulum mevcut çalışan kopyayı bozmaz.
/// - Geçici sunucu hataları (429, 5xx …) birkaç kez aralıklı yeniden denenir.
public enum ComponentInstaller {
    public static func install(_ component: DownloadableComponent,
                               cancel: CancellationFlag,
                               progress: @escaping ProgressReport) async throws {
        try check(cancel)
        if component.isAvailable { progress(1, "Hazır"); return }

        let fm = FileManager.default
        let root = ToolLocator.componentsRoot
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let staging = root.appendingPathComponent(".staging-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        let content = staging.appendingPathComponent("content", isDirectory: true)
        try fm.createDirectory(at: content, withIntermediateDirectories: false)

        let packages = ComponentCatalog.packages(for: component)
        for (index, package) in packages.enumerated() {
            try check(cancel)
            let file = staging.appendingPathComponent("download-\(index)")
            let share = 1.0 / Double(packages.count)
            // İndirme, her paketin payının %85'i; kalan kısım açma ve kopyalama.
            try await fetchFirstAvailable(package, to: file, cancel: cancel) { fraction in
                progress(fraction.map { (Double(index) + $0 * 0.85) * share }, "İndiriliyor: \(package.label)…")
            }
            try check(cancel)
            progress((Double(index) + 0.85) * share, "Doğrulanıyor ve hazırlanıyor…")
            guard try sha256(of: file) == package.sha256 else {
                throw ConversionError.failed("\(package.label) indirmesinin doğrulama özeti beklenenle uyuşmuyor. Hiçbir şey kurulmadı.")
            }
            try unpack(file, form: package.form, into: content, scratch: staging, cancel: cancel)
            try? fm.removeItem(at: file)
        }

        try check(cancel)
        let target = root.appendingPathComponent(component.folderName, isDirectory: true)
        try publish(content, to: target) { folder in
            component.tools.allSatisfy { tool in
                guard let relative = ComponentCatalog.relativePath(of: tool) else { return false }
                // relativePath "<klasör>/<yol>" biçimindedir; klasör adı çıkarılıp kontrol edilir.
                let inside = relative.split(separator: "/").dropFirst().joined(separator: "/")
                return ToolLocator.isRunnable(folder.appendingPathComponent(inside))
            }
        }
        progress(1, "Hazır")
    }

    // MARK: - Açma

    static func unpack(_ file: URL, form: ComponentCatalog.Package.Form, into content: URL,
                       scratch: URL, cancel: CancellationFlag) throws {
        let fm = FileManager.default
        switch form {
        case .zippedExecutable(let tool):
            let folder = scratch.appendingPathComponent("unzip-" + UUID().uuidString, isDirectory: true)
            try ToolProcess.run(URL(fileURLWithPath: "/usr/bin/ditto"), ["-x", "-k", file.path, folder.path], cancel: cancel)
            defer { try? fm.removeItem(at: folder) }
            let found = folder.appendingPathComponent(tool)
            let values = try? found.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values?.isRegularFile == true, values?.isSymbolicLink != true else {
                throw ConversionError.failed("İndirilen arşivde \(tool) dosyası yok.")
            }
            let destination = content.appendingPathComponent(tool)
            try fm.moveItem(at: found, to: destination)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destination.path)

        case .executable(let tool):
            let destination = content.appendingPathComponent(tool)
            try fm.moveItem(at: file, to: destination)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destination.path)

        case .diskImageApp(let name):
            let mount = scratch.appendingPathComponent("mount", isDirectory: true)
            try fm.createDirectory(at: mount, withIntermediateDirectories: true)
            let hdiutil = URL(fileURLWithPath: "/usr/bin/hdiutil")
            try ToolProcess.run(hdiutil, ["attach", "-nobrowse", "-readonly", "-noautoopen",
                                          "-mountpoint", mount.path, file.path], cancel: cancel)
            defer { _ = try? ToolProcess.run(hdiutil, ["detach", "-force", mount.path]) }
            try ToolProcess.run(URL(fileURLWithPath: "/usr/bin/ditto"),
                                [mount.appendingPathComponent(name).path,
                                 content.appendingPathComponent(name).path], cancel: cancel)
        }
    }

    /// Hazır klasörü hedefe koyar. Hedef zaten eksiksizse dokunulmaz. Eski (eksik) bir kopya
    /// varsa önce kenara alınır; yerleştirme başarısız olursa geri getirilir.
    static func publish(_ staged: URL, to target: URL, isComplete: (URL) -> Bool) throws {
        let fm = FileManager.default
        guard isComplete(staged) else {
            throw ConversionError.failed("İndirilen bileşen eksik. Lütfen yeniden deneyin.")
        }
        if isComplete(target) { return }
        let aside = target.deletingLastPathComponent().appendingPathComponent(".old-" + UUID().uuidString)
        let hadOld = OutputNaming.occupied(target)
        if hadOld { try fm.moveItem(at: target, to: aside) }
        do {
            try fm.moveItem(at: staged, to: target)
        } catch {
            if hadOld { try? fm.moveItem(at: aside, to: target) }
            throw error
        }
        if hadOld { try? fm.removeItem(at: aside) }
    }

    // MARK: - İndirme

    static let retryDelays: [Double] = [5, 15, 40]

    /// Kaynakları sırayla dener; iptal hiçbir zaman "kaynak başarısız" sayılmaz.
    static func fetchFirstAvailable(_ package: ComponentCatalog.Package, to file: URL,
                                    cancel: CancellationFlag,
                                    progress: @escaping @Sendable (Double?) -> Void) async throws {
        var lastError: Error = ConversionError.failed("İndirme kaynağı tanımlı değil.")
        for source in package.sources {
            do {
                try await withRetries(cancel: cancel) {
                    try await Download.fetch(source, to: file, limit: ComponentCatalog.sizeLimit,
                                             cancel: cancel, progress: progress)
                }
                return
            } catch {
                try check(cancel)
                if error is CancellationError { throw error }
                lastError = error
            }
        }
        throw lastError
    }

    /// Geçici bir sunucu hatasında belirli aralıklarla yeniden dener; kalıcı hatada (404 …) hemen vazgeçer.
    static func withRetries(delays: [Double] = retryDelays, cancel: CancellationFlag,
                            _ attempt: () async throws -> Void) async throws {
        var waits = delays[...]
        while true {
            try check(cancel)
            do {
                try await attempt()
                return
            } catch let error as HTTPStatusError where error.isTemporary && !waits.isEmpty {
                try await Task.sleep(nanoseconds: UInt64(waits.removeFirst() * 1_000_000_000))
            }
        }
    }

    static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var digest = SHA256()
        while let block = try handle.read(upToCount: 1 << 20), !block.isEmpty { digest.update(data: block) }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func check(_ cancel: CancellationFlag) throws {
        try cancel.throwIfCancelled()
        try Task.checkCancellation()
    }
}

/// Başarısız bir HTTP yanıtı; hangi sunucunun hata verdiği kullanıcıya gösterilir.
struct HTTPStatusError: LocalizedError, Equatable {
    let code: Int
    let host: String
    var isTemporary: Bool { [408, 425, 429].contains(code) || (500...599).contains(code) }
    var errorDescription: String? { "\(host) sunucusu HTTP \(code) hatası verdi." }
}

/// Akış olarak indirir: veri geldikçe dosyaya yazılır, boyut sınırı aşılırsa hemen durur.
private final class Download: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let handle: FileHandle
    private let limit: Int64
    private let progress: @Sendable (Double?) -> Void
    private var expected: Int64 = -1
    private var received: Int64 = 0
    private var failure: Error?
    private var continuation: CheckedContinuation<Void, Error>?

    private init(handle: FileHandle, limit: Int64, progress: @escaping @Sendable (Double?) -> Void) {
        self.handle = handle
        self.limit = limit
        self.progress = progress
    }

    static func fetch(_ url: URL, to file: URL, limit: Int64, cancel: CancellationFlag,
                      progress: @escaping @Sendable (Double?) -> Void) async throws {
        guard url.scheme == "https" else { throw ConversionError.failed("Yalnızca HTTPS indirmelerine izin verilir.") }
        try? FileManager.default.removeItem(at: file)
        guard FileManager.default.createFile(atPath: file.path, contents: nil) else {
            throw ConversionError.failed("İndirme dosyası oluşturulamadı.")
        }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        let delegate = Download(handle: handle, limit: limit, progress: progress)
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: url)
        cancel.onRaise { task.cancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                delegate.continuation = continuation
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
        try cancel.throwIfCancelled()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url?.scheme == "https" ? request : nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, http.url?.scheme == "https" else {
            failure = ConversionError.failed("Sunucu güvenli (HTTPS) bir yanıt vermedi.")
            completionHandler(.cancel); return
        }
        guard (200...299).contains(http.statusCode) else {
            failure = HTTPStatusError(code: http.statusCode, host: http.url?.host ?? "?")
            completionHandler(.cancel); return
        }
        expected = http.expectedContentLength
        if expected > limit {
            failure = ConversionError.failed("İndirme beklenenden çok büyük.")
            completionHandler(.cancel); return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil else { return }
        received += Int64(data.count)
        guard received <= limit else {
            failure = ConversionError.failed("İndirme beklenenden çok büyük.")
            dataTask.cancel(); return
        }
        do { try handle.write(contentsOf: data) } catch { failure = error; dataTask.cancel(); return }
        progress(expected > 0 ? Double(received) / Double(expected) : nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let continuation else { return }
        self.continuation = nil
        if let problem = failure ?? error {
            if failure == nil, (problem as? URLError)?.code == .cancelled {
                continuation.resume(throwing: CancellationError())
            } else {
                continuation.resume(throwing: problem)
            }
        } else if received == 0 {
            continuation.resume(throwing: ConversionError.failed("Sunucu boş bir dosya gönderdi."))
        } else {
            continuation.resume()
        }
    }
}
