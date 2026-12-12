import AppKit
import MySettingsKit

/// Geliştirme testleri. Gerçek panoya ve gerçek geçmişe dokunmaz: özel bir NSPasteboard ve geçici klasör kullanır.
///   MySettings --clipboard-selftest
///   MySettings --clipboard-demo [--snapshot <png>]   (örnek kayıtlarla paneli açar)
@MainActor enum ClipboardSelfTest {
    static func isolatedManager() -> (ClipboardManager, NSPasteboard, URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MySettings-cliptest-\(UUID().uuidString)")
        let board = NSPasteboard(name: NSPasteboard.Name("MySettingsSelfTest-\(UUID().uuidString)"))
        return (ClipboardManager(store: ClipboardStore(folder: folder), board: board, isolated: true), board, folder)
    }

    static func png(_ w: Int, _ h: Int, _ color: CGColor) -> Data {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(color); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(.white); ctx.fill(CGRect(x: w / 4, y: h / 4, width: w / 2, height: h / 2))
        return ImageFileWriter.pngData(ctx.makeImage()!)!
    }

    static func run() {
        func check(_ ok: Bool, _ what: String) { print("CLIPTEST", ok ? "OK  " : "FAIL", what); fflush(stdout) }
        let (manager, board, folder) = isolatedManager()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: folder) }

        board.clearContents(); board.setString("Merhaba dünya", forType: .string); manager.poll()
        check(manager.history.items.map(\.text) == ["Merhaba dünya"], "metin kaydedildi")

        board.clearContents()
        board.declareTypes([.string, NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")], owner: nil)
        board.setString("gizli-şifre-123", forType: .string)
        manager.poll()
        check(manager.history.items.count == 1 && manager.lastSkip != nil, "gizli işaretli kopyalama atlandı: \(manager.lastSkip ?? "-")")

        board.clearContents(); board.setData(png(40, 30, CGColor(red: 0, green: 0.4, blue: 1, alpha: 1)), forType: .png); manager.poll()
        check(manager.history.items.first?.kind == .image && manager.history.items.count == 2, "görsel kaydedildi")
        let imageFile = manager.history.items.first.flatMap(manager.imageURL)
        check(imageFile.map { FileManager.default.fileExists(atPath: $0.path) } == true, "görsel dosyası diskte")

        board.clearContents(); board.setString("Merhaba dünya", forType: .string); manager.poll()
        check(manager.history.items.count == 2 && manager.history.items.first?.text == "Merhaba dünya", "yinelenen içerik öne alındı")

        manager.poll()
        check(manager.history.items.count == 2, "değişiklik yokken yeni kayıt yok")

        let image = manager.history.items[1]
        manager.use(image, paste: false)
        manager.poll()
        check(board.data(forType: .png) != nil && manager.history.items.first?.id == image.id && manager.history.items.count == 2,
              "geçmişten kopyalama panoya yazdı, yeniden kaydedilmedi")

        manager.togglePin(manager.history.items[1])
        manager.clear(keepPinned: true)
        check(manager.history.items.count == 1 && manager.history.items[0].pinned, "sabitlenen korundu")
        check(imageFile.map { !FileManager.default.fileExists(atPath: $0.path) } == true, "temizlenen görselin dosyası silindi")

        manager.saveNow()
        let reloaded = ClipboardStore(folder: folder).load(limit: 100)
        check(reloaded == manager.history, "diske kaydedilip geri yüklendi")

        manager.clear(keepPinned: false)
        check(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("history.json").path), "tümünü silince dosya kalmadı")
        exit(0)
    }

    /// Panele gerçek tuş olayları gönderir: ↓ ↓ ⌘P, yazarak arama, ↩ ile seçim.
    static func keyTest() {
        func check(_ ok: Bool, _ what: String) { print("KEYTEST", ok ? "OK  " : "FAIL", what); fflush(stdout) }
        let manager = demo()
        let controller = ClipboardPanelController.shared
        let state = controller.state
        func key(_ code: UInt16, _ chars: String, _ mods: NSEvent.ModifierFlags = []) {
            guard let window = NSApp.keyWindow,
                  let down = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: window.windowNumber,
                                              context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) else { return }
            window.sendEvent(down)
        }
        func after(_ t: Double, _ body: @escaping () -> Void) {
            let box = UncheckedBox(body) // yalnızca ana iş parçacığında çalışır
            DispatchQueue.main.asyncAfter(deadline: .now() + t) { box.value() }
        }
        let order = { manager.history.pinned.map(\.id) + manager.history.recent.map(\.id) }
        after(1.0) {
            check(NSApp.keyWindow is KeyPanel, "panel klavye odağında")
            check(NSApp.keyWindow?.firstResponder is NSTextView, "arama kutusu odakta (\(String(describing: NSApp.keyWindow?.firstResponder)))")
            check(state.selection == order().first, "ilk kayıt seçili")
            key(125, "\u{F701}"); key(125, "\u{F701}")
        }
        after(1.4) {
            check(state.selection == order()[2], "↓ ↓ üçüncü kayda indi")
            key(126, "\u{F700}")
            key(35, "p", .command)
        }
        after(1.8) {
            check(manager.history.pinned.count == 2, "⌘P ikinci kaydı sabitledi")
            for (code, ch) in [(UInt16(17), "t"), (31, "o"), (35, "p"), (37, "l")] { key(code, ch) }
        }
        after(2.4) {
            check(state.query == "topl", "yazılan arama kutusuna gitti: \(state.query)")
            key(36, "\r")
        }
        after(2.9) {
            check(!controller.isVisible, "↩ paneli kapattı")
            check(manager.board.string(forType: .string)?.hasPrefix("Toplantı notları") == true, "↩ aranan kaydı panoya yazdı")
            controller.show()
        }
        after(3.4) {
            key(53, "\u{1B}")
        }
        after(3.8) {
            check(!controller.isVisible, "esc paneli kapattı")
            manager.board.releaseGlobally()
            exit(0)
        }
    }

    /// Örnek kayıtlarla paneli gösterir (ekran görüntüsü testi için).
    @discardableResult
    static func demo() -> ClipboardManager {
        let (manager, board, _) = isolatedManager()
        let samples: [() -> Void] = [
            { board.clearContents(); board.setData(png(120, 80, CGColor(red: 0.9, green: 0.3, blue: 0.2, alpha: 1)), forType: .png) },
            { board.clearContents(); board.writeObjects([URL(fileURLWithPath: "/Applications/Safari.app") as NSURL,
                                                         URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app") as NSURL]) },
            { board.clearContents(); board.setString("Toplantı notları:\n- Bütçe onaylandı\n- Sunum cuma günü", forType: .string) },
            { board.clearContents(); board.setString("https://www.apple.com/tr/", forType: .string) },
            { board.clearContents(); board.setString("İstanbul, Kadıköy 34710", forType: .string) },
        ]
        for s in samples { s(); manager.poll() }
        if let address = manager.history.items.first(where: { $0.text?.hasPrefix("İstanbul") == true }) { manager.togglePin(address) }
        ClipboardPanelController.shared.manager = manager
        NSApp.activate(ignoringOtherApps: true)
        ClipboardPanelController.shared.show()
        return manager
    }
}

private struct UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}
