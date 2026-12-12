@testable import ConversionKit
import XCTest

final class ConversionKitTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = try OutputNaming.scratchFolder()
    }
    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func make(_ name: String, _ text: String = "x") -> URL {
        let url = folder.appendingPathComponent(name)
        FileManager.default.createFile(atPath: url.path, contents: Data(text.utf8))
        return url
    }

    // MARK: Adlandırma

    func testFreeURLAddsCounterWhenTaken() {
        let input = make("Rapor.png")
        XCTAssertEqual(OutputNaming.freeURL(for: input, extension: "jpg").lastPathComponent, "Rapor.jpg")
        _ = make("Rapor.jpg")
        XCTAssertEqual(OutputNaming.freeURL(for: input, extension: ".JPG").lastPathComponent, "Rapor 2.jpg")
        _ = make("Rapor 2.jpg")
        XCTAssertEqual(OutputNaming.freeURL(for: input, extension: "jpg").lastPathComponent, "Rapor 3.jpg")
        XCTAssertEqual(OutputNaming.freeURL(for: input, extension: "png", suffix: " - küçük").lastPathComponent,
                       "Rapor - küçük.png")
    }

    func testDanglingSymlinkCountsAsTaken() throws {
        let input = make("a.txt")
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("a.pdf"),
                                                   withDestinationURL: folder.appendingPathComponent("yok"))
        XCTAssertEqual(OutputNaming.freeURL(for: input, extension: "pdf").lastPathComponent, "a 2.pdf")
    }

    func testLongNamesAreShortenedButKeepSuffixAndExtension() {
        let stem = String(repeating: "ş", count: 300)
        let name = OutputNaming.fittedName(stem: stem, tail: " - kopya 2", extension: "jpeg")
        XCTAssertLessThanOrEqual(name.decomposedStringWithCanonicalMapping.utf16.count, 255)
        XCTAssertTrue(name.hasSuffix("ş - kopya 2.jpeg"))
    }

    func testMoveNeverOverwrites() throws {
        let target = folder.appendingPathComponent("hedef", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: target.appendingPathComponent("not.txt").path, contents: Data("eski".utf8))
        let source = make("not.txt", "yeni")
        let landed = try OutputNaming.move(source, into: target)
        XCTAssertEqual(landed.lastPathComponent, "not 2.txt")
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("not.txt"), encoding: .utf8), "eski")
        XCTAssertEqual(try String(contentsOf: landed, encoding: .utf8), "yeni")
    }

    func testCheckOutputsRejectsEmptyFiles() {
        let empty = make("bos.txt", "")
        XCTAssertThrowsError(try OutputNaming.checkOutputs([empty]))
        XCTAssertThrowsError(try OutputNaming.checkOutputs([]))
        XCTAssertNoThrow(try OutputNaming.checkOutputs([make("dolu.txt")]))
    }

    // MARK: İptal

    func testCancellationFlagRunsHandlersOnce() {
        let flag = CancellationFlag()
        let counter = Counter()
        flag.onRaise { counter.add() }
        flag.raise(); flag.raise()
        flag.onRaise { counter.add() }   // kalkmış işarete eklenen iş hemen çalışır
        XCTAssertEqual(counter.value, 2)
        XCTAssertThrowsError(try flag.throwIfCancelled()) { XCTAssertEqual($0 as? ConversionError, .cancelled) }
    }

    // MARK: Süreç

    func testProcessCapturesOutputAndReportsFailure() throws {
        let output = try ToolProcess.run(URL(fileURLWithPath: "/bin/echo"), ["merhaba"])
        XCTAssertEqual(output.text, "merhaba\n")
        XCTAssertThrowsError(try ToolProcess.run(URL(fileURLWithPath: "/bin/sh"), ["-c", "echo sorun >&2; exit 3"])) {
            XCTAssertEqual(($0 as? ConversionError)?.errorDescription, "sorun")
        }
    }

    func testProcessHandlesLargeOutput() throws {
        // 1 MB'tan büyük hata çıktısı boru tamponunu doldurur; süreç kilitlenmemeli.
        let output = try ToolProcess.run(URL(fileURLWithPath: "/bin/sh"),
                                         ["-c", "head -c 3000000 /dev/zero >&2; head -c 2000000 /dev/zero"])
        XCTAssertEqual(output.standardOutput.count, 2_000_000)
        XCTAssertEqual(output.standardError.count, 3_000_000)
    }

    func testProcessStopsWhenCancelled() {
        let flag = CancellationFlag()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { flag.raise() }
        let start = Date()
        XCTAssertThrowsError(try ToolProcess.run(URL(fileURLWithPath: "/bin/sleep"), ["20"], cancel: flag)) {
            XCTAssertEqual($0 as? ConversionError, .cancelled)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    func testFFmpegInputsAreRestrictedToLocalProtocols() {
        let args = ToolProcess.restrictingNetwork(["-y", "-i", "a.mp4", "-i", "b.wav", "out.mp4"], tool: "ffmpeg")
        XCTAssertEqual(args, ["-y",
                              "-protocol_whitelist", "file,pipe,crypto,data", "-i", "a.mp4",
                              "-protocol_whitelist", "file,pipe,crypto,data", "-i", "b.wav", "out.mp4"])
        let custom = ToolProcess.restrictingNetwork(["-protocol_whitelist", "file", "-i", "a.mp4"], tool: "ffmpeg")
        XCTAssertEqual(custom, ["-protocol_whitelist", "file", "-i", "a.mp4"])
        XCTAssertEqual(ToolProcess.restrictingNetwork(["x.mp4"], tool: "ffprobe").prefix(2),
                       ["-protocol_whitelist", "file,pipe,crypto,data"])
        XCTAssertEqual(ToolProcess.restrictingNetwork(["-i", "a"], tool: "soffice"), ["-i", "a"])
    }

    // MARK: Araç bulma

    func testLocatorRejectsFoldersAndEmptyFiles() throws {
        XCTAssertFalse(ToolLocator.isRunnable(folder))
        let empty = make("bos-arac", "")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: empty.path)
        XCTAssertFalse(ToolLocator.isRunnable(empty))
        XCTAssertTrue(ToolLocator.isRunnable(URL(fileURLWithPath: "/bin/sh")))
        XCTAssertNotNil(ToolLocator.find("exiftool"), "Paketteki ExifTool bulunmalı")
        XCTAssertThrowsError(try ToolLocator.require("olmayan-arac-xyz")) {
            XCTAssertEqual($0 as? ConversionError, .toolMissing("olmayan-arac-xyz"))
        }
    }

    // MARK: Kurulum

    func testPublishReplacesIncompleteCopyAndKeepsCompleteOne() throws {
        let fm = FileManager.default
        let complete: (URL) -> Bool = { fm.fileExists(atPath: $0.appendingPathComponent("tamam").path) }
        let target = folder.appendingPathComponent("bilesen")
        try fm.createDirectory(at: target, withIntermediateDirectories: true)   // eksik eski kopya
        let staged = folder.appendingPathComponent("hazir")
        try fm.createDirectory(at: staged, withIntermediateDirectories: true)
        fm.createFile(atPath: staged.appendingPathComponent("tamam").path, contents: Data("1".utf8))
        try ComponentInstaller.publish(staged, to: target, isComplete: complete)
        XCTAssertTrue(complete(target))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(".old-") }, [])

        // Eksik hazırlık kurulmaz; mevcut eksiksiz kopyaya dokunulmaz.
        let partial = folder.appendingPathComponent("yarim")
        try fm.createDirectory(at: partial, withIntermediateDirectories: true)
        XCTAssertThrowsError(try ComponentInstaller.publish(partial, to: target, isComplete: complete))
        XCTAssertTrue(complete(target))
    }

    func testRetriesOnlyTemporaryServerErrors() async throws {
        let attempts = Counter()
        try await ComponentInstaller.withRetries(delays: [0, 0, 0], cancel: CancellationFlag()) {
            attempts.add()
            if attempts.value < 3 { throw HTTPStatusError(code: 503, host: "ornek") }
        }
        XCTAssertEqual(attempts.value, 3)

        let permanent = Counter()
        do {
            try await ComponentInstaller.withRetries(delays: [0, 0, 0], cancel: CancellationFlag()) {
                permanent.add(); throw HTTPStatusError(code: 404, host: "ornek")
            }
            XCTFail("404 yeniden denenmemeli")
        } catch {
            XCTAssertEqual(permanent.value, 1)
            XCTAssertEqual(error.localizedDescription, "ornek sunucusu HTTP 404 hatası verdi.")
        }
    }

    func testSHA256AndZipUnpack() throws {
        let tool = make("ffprobe", "#!/bin/sh\necho ok\n")
        // Bilinen değer: boş olmayan sabit içerik için `shasum -a 256` ile aynı sonuç.
        let known = make("bilinen", "abc")
        XCTAssertEqual(try ComponentInstaller.sha256(of: known),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")

        let zip = folder.appendingPathComponent("paket.zip")
        try ToolProcess.run(URL(fileURLWithPath: "/usr/bin/ditto"), ["-c", "-k", tool.path, zip.path])
        let content = folder.appendingPathComponent("content")
        try FileManager.default.createDirectory(at: content, withIntermediateDirectories: true)
        try ComponentInstaller.unpack(zip, form: .zippedExecutable(tool: "ffprobe"), into: content,
                                      scratch: folder, cancel: CancellationFlag())
        let installed = content.appendingPathComponent("ffprobe")
        XCTAssertTrue(ToolLocator.isRunnable(installed))
        XCTAssertEqual(try ToolProcess.run(installed, []).text, "ok\n")

        XCTAssertThrowsError(try ComponentInstaller.unpack(zip, form: .zippedExecutable(tool: "ffmpeg"), into: content,
                                                           scratch: folder, cancel: CancellationFlag()))
    }

    func testCatalogPathsMatchExistingInstallFolders() {
        XCTAssertEqual(ComponentCatalog.relativePath(of: "ffmpeg"), "media-v1/ffmpeg")
        XCTAssertEqual(ComponentCatalog.relativePath(of: "soffice"), "office-26.8.1/LibreOffice.app/Contents/MacOS/soffice")
        for component in DownloadableComponent.allCases {
            for package in ComponentCatalog.packages(for: component) {
                XCTAssertEqual(package.sha256.count, 64)
                XCTAssertTrue(package.sources.allSatisfy { $0.scheme == "https" })
            }
        }
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func add() { lock.lock(); count += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}

/// Gerçek ağ indirmesi: yalnızca MYSETTINGS_NETWORK_TESTS=1 ile çalışır.
final class ConversionKitNetworkTests: XCTestCase {
    func testDownloadVerifyAndUnpackFFprobe() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MYSETTINGS_NETWORK_TESTS"] == "1")
        let folder = try OutputNaming.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let package = ComponentCatalog.packages(for: .media)[1]
        XCTAssertEqual(package.label, "ffprobe")
        let file = folder.appendingPathComponent("download")
        let seen = ProgressBox()
        try await ComponentInstaller.fetchFirstAvailable(package, to: file, cancel: CancellationFlag()) { seen.set($0) }
        XCTAssertEqual(try ComponentInstaller.sha256(of: file), package.sha256)
        XCTAssertEqual(seen.last ?? 0, 1, accuracy: 0.001)
        let content = folder.appendingPathComponent("content")
        try FileManager.default.createDirectory(at: content, withIntermediateDirectories: true)
        try ComponentInstaller.unpack(file, form: package.form, into: content, scratch: folder, cancel: CancellationFlag())
        let version = try ToolProcess.run(content.appendingPathComponent("ffprobe"), ["-version"]).text
        XCTAssertTrue(version.hasPrefix("ffprobe version"), version)
    }

    func testCancelStopsDownload() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MYSETTINGS_NETWORK_TESTS"] == "1")
        let folder = try OutputNaming.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let flag = CancellationFlag()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { flag.raise() }
        do {
            try await ComponentInstaller.fetchFirstAvailable(ComponentCatalog.packages(for: .office)[0],
                                                             to: folder.appendingPathComponent("d"), cancel: flag) { _ in }
            XCTFail("İptal edilmeliydi")
        } catch {
            XCTAssertEqual(error as? ConversionError, .cancelled)
        }
    }
}

private final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Double?
    func set(_ v: Double?) { lock.lock(); if let v { value = v }; lock.unlock() }
    var last: Double? { lock.lock(); defer { lock.unlock() }; return value }
}
