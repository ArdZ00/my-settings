import ConversionKit
import XCTest
@testable import ConversionKit

final class LinkDownloaderTests: XCTestCase {
    func testFindsLinkInPastedText() {
        XCTAssertEqual(LinkDownloader.link(in: "şuna bak: https://youtu.be/abc?t=3 güzel")?.absoluteString, "https://youtu.be/abc?t=3")
        XCTAssertNil(LinkDownloader.link(in: "bağlantı yok"))
        XCTAssertNil(LinkDownloader.link(in: "file:///etc/passwd"))
    }

    func testArguments() {
        let url = URL(string: "https://www.youtube.com/watch?v=x")!
        let tools = URL(fileURLWithPath: "/t/ffmpeg"), deno = URL(fileURLWithPath: "/t/deno"), out = URL(fileURLWithPath: "/o")
        let mp3 = LinkDownloader.arguments(for: url, options: .init(kind: .mp3), ffmpeg: tools, deno: deno, into: out)
        XCTAssertTrue(mp3.contains("--audio-format") && mp3.contains("mp3") && mp3.contains("--no-playlist"))
        XCTAssertEqual(mp3.suffix(2), ["--", url.absoluteString], "bağlantı seçenek olarak yorumlanamaz")
        XCTAssertTrue(mp3.contains("deno:/t/deno"))
        XCTAssertEqual(mp3[mp3.firstIndex(of: "--ffmpeg-location")! + 1], "/t")
        let mp4 = LinkDownloader.arguments(for: url, options: .init(kind: .mp4, quality: .p720, wholePlaylist: true),
                                           ffmpeg: tools, deno: deno, into: out)
        XCTAssertTrue(mp4.contains("--merge-output-format") && mp4.contains("--yes-playlist"))
        XCTAssertTrue(mp4.contains { $0.contains("height<=720") })
    }

    func testErrorsAreExplained() {
        XCTAssertTrue(LinkDownloader.explain("ERROR: [youtube] abc: Private video. Sign in if you've been granted access").hasPrefix("Bu video gizli"))
        XCTAssertTrue(LinkDownloader.explain("ERROR: Unsupported URL: https://example.com").hasPrefix("Bu bağlantı desteklenmiyor"))
        XCTAssertTrue(LinkDownloader.explain("ERROR: [youtube] x: Video unavailable").hasPrefix("Video kullanılamıyor"))
    }

    func testRejectsNonWebLinks() {
        XCTAssertThrowsError(try LinkDownloader.download(URL(fileURLWithPath: "/etc/hosts"), options: .init(kind: .mp3),
                                                         to: FileManager.default.temporaryDirectory))
    }
}

/// Gerçek indirme: MYSETTINGS_NETWORK_TESTS=1 ile çalışır (bileşenleri de kurar).
final class LinkDownloaderNetworkTests: XCTestCase {
    func testDownloadsMP3AndMP4() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MYSETTINGS_NETWORK_TESTS"] == "1", "ağ testleri kapalı")
        for component in [DownloadableComponent.media, .web] where !component.isAvailable {
            try await ComponentInstaller.install(component, cancel: CancellationFlag()) { _, _ in }
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ms-link-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = URL(string: "https://www.youtube.com/watch?v=jNQXAC9IVRw")!   // "Me at the zoo", 19 sn
        let steps = Steps()
        let mp3 = try LinkDownloader.download(url, options: .init(kind: .mp3), to: folder) { value, _ in steps.add(value) }
        XCTAssertEqual(mp3.map(\.lastPathComponent), ["Me at the zoo.mp3"])
        XCTAssertEqual(steps.values.last ?? nil, 1)
        let mp4 = try LinkDownloader.download(url, options: .init(kind: .mp4), to: folder)
        XCTAssertEqual(mp4.map(\.lastPathComponent), ["Me at the zoo.mp4"])
        let probe = try MediaConverter.probe(mp4[0])
        XCTAssertTrue(probe.hasVideo && probe.hasAudio)
        XCTAssertEqual(probe.duration ?? 0, 19, accuracy: 1.5)
        // Aynı dosya ikinci kez indirilince üzerine yazılmaz.
        let again = try LinkDownloader.download(url, options: .init(kind: .mp3), to: folder)
        XCTAssertEqual(again.map(\.lastPathComponent), ["Me at the zoo 2.mp3"])
    }

    final class Steps: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var values: [Double?] = []
        func add(_ value: Double?) { lock.lock(); values.append(value); lock.unlock() }
    }
}
