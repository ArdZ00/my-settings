import Foundation

/// Harici bir komut satırı aracının çıktısı.
public struct ToolOutput: Sendable {
    public let standardOutput: Data
    public let standardError: Data
    public let exitCode: Int32
    public var text: String { String(decoding: standardOutput, as: UTF8.self) }
}

/// Harici araçları (ffmpeg, LibreOffice, exiftool …) çalıştırır.
/// - İptal işareti kalkınca süreç önce kibarca (SIGTERM), 2 sn sonra zorla (SIGKILL) durdurulur.
/// - Çıktı ve hata akışları aynı anda okunur; büyük tanılama çıktısı süreci kilitlemez.
/// - ffmpeg/ffprobe yalnızca yerel girdileri açabilir (ağ protokolleri kapalı).
public enum ToolProcess {
    /// ffmpeg'in açmasına izin verilen girdi protokolleri: yalnızca yerel dosya ve borular.
    static let localProtocols = "file,pipe,crypto,data"

    @discardableResult
    public static func run(_ executable: URL, _ arguments: [String],
                           workingDirectory: URL? = nil,
                           environment: [String: String] = [:],
                           cancel: CancellationFlag = CancellationFlag(),
                           onOutput: (@Sendable (Data) -> Void)? = nil) throws -> ToolOutput {
        try cancel.throwIfCancelled()
        let process = Process()
        process.executableURL = executable
        process.arguments = restrictingNetwork(arguments, tool: executable.lastPathComponent)
        process.currentDirectoryURL = workingDirectory
        if !environment.isEmpty {
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        }
        let outPipe = Pipe(), errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        let collected = Collected(keepLimit: onOutput == nil ? nil : 2_000_000)
        let readers = DispatchGroup()
        readers.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            // availableData, veri geldiği anda döner: kısa ilerleme satırları beklemez.
            while case let chunk = outPipe.fileHandleForReading.availableData, !chunk.isEmpty {
                collected.appendOutput(chunk)
                onOutput?(chunk)
            }
            readers.leave()
        }
        readers.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            collected.setErrors(errPipe.fileHandleForReading.readDataToEndOfFile())
            readers.leave()
        }

        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do {
            try process.run()
        } catch {
            try? outPipe.fileHandleForWriting.close()
            try? errPipe.fileHandleForWriting.close()
            readers.wait()
            throw ConversionError.failed("\(executable.lastPathComponent) başlatılamadı: \(error.localizedDescription)")
        }
        Registry.shared.add(process)
        defer { Registry.shared.remove(process) }
        cancel.onRaise { [weak process] in
            guard let process, process.isRunning else { return }
            process.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [weak process] in
                if let process, process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
        finished.wait()
        // Süreç bittiği halde akışları devralan bir alt süreç kalmışsa iptal yine dinlenir.
        while readers.wait(timeout: .now() + 0.05) == .timedOut {
            if cancel.isRaised { break }
        }
        try cancel.throwIfCancelled()

        let output = ToolOutput(standardOutput: collected.output, standardError: collected.errors,
                                exitCode: process.terminationStatus)
        guard output.exitCode == 0 else {
            let detail = String(decoding: output.standardError.suffix(6000), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw ConversionError.failed(detail.isEmpty
                ? "\(executable.lastPathComponent) \(output.exitCode) koduyla sonlandı."
                : detail)
        }
        return output
    }

    /// Uygulama kapanırken hâlâ çalışan tüm araçları durdurur.
    public static func stopAll() { Registry.shared.terminateAll() }

    /// ffmpeg `-protocol_whitelist` ayarını yalnızca kendisinden sonraki ilk `-i` için uygular;
    /// bu yüzden her girdiden önce ayrı ayrı eklenir. ffprobe'da tek girdi vardır.
    static func restrictingNetwork(_ arguments: [String], tool: String) -> [String] {
        switch tool {
        case "ffprobe":
            return arguments.contains("-protocol_whitelist")
                ? arguments : ["-protocol_whitelist", localProtocols] + arguments
        case "ffmpeg":
            var result: [String] = []
            var pendingWhitelist = false
            var iterator = arguments.makeIterator()
            while let argument = iterator.next() {
                if argument == "-protocol_whitelist", let value = iterator.next() {
                    result += [argument, value]
                    pendingWhitelist = true
                } else if argument == "-i", let input = iterator.next() {
                    if !pendingWhitelist { result += ["-protocol_whitelist", localProtocols] }
                    result += [argument, input]
                    pendingWhitelist = false
                } else {
                    result.append(argument)
                }
            }
            return result
        default:
            return arguments
        }
    }

    private final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private let keepLimit: Int?
        private var out = Data()
        private var err = Data()
        init(keepLimit: Int?) { self.keepLimit = keepLimit }
        func appendOutput(_ data: Data) {
            lock.lock(); defer { lock.unlock() }
            out.append(data)
            // Akış dinleniyorsa (ilerleme), bellekte yalnızca son kısım tutulur.
            if let keepLimit, out.count > keepLimit { out = out.suffix(keepLimit) }
        }
        func setErrors(_ data: Data) { lock.lock(); err = data; lock.unlock() }
        var output: Data { lock.lock(); defer { lock.unlock() }; return out }
        var errors: Data { lock.lock(); defer { lock.unlock() }; return err }
    }

    private final class Registry: @unchecked Sendable {
        static let shared = Registry()
        private let lock = NSLock()
        private var running: [ObjectIdentifier: Process] = [:]
        func add(_ p: Process) { lock.lock(); running[ObjectIdentifier(p)] = p; lock.unlock() }
        func remove(_ p: Process) { lock.lock(); running[ObjectIdentifier(p)] = nil; lock.unlock() }
        func terminateAll() {
            lock.lock(); let all = Array(running.values); lock.unlock()
            all.filter(\.isRunning).forEach { $0.terminate() }
        }
    }
}
