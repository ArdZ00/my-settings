import AppKit
import Carbon.HIToolbox
import Combine
import MySettingsKit

/// Pano geçmişi: panoyu yarım saniyede bir kontrol eder, gizlilik kurallarına uyan içeriği yerel olarak saklar.
@MainActor final class ClipboardManager: ObservableObject {
    static let shared = ClipboardManager()
    static let hotKeyID: UInt32 = 1

    @Published private(set) var history: ClipboardHistory
    /// Son atlanan kopyalamanın nedeni (ayarlarda gösterilir).
    @Published private(set) var lastSkip: String?
    @Published private(set) var hotKeyConflict = false

    let store: ClipboardStore
    let board: NSPasteboard
    private let settings = AppSettings.shared
    private var timer: Timer?
    private var lastChange: Int
    private var saveWork: DispatchWorkItem?
    private var bag: Set<AnyCancellable> = []
    /// Test: kendi panosu ve klasörü olan, sistem panosuna dokunmayan örnek.
    let isolated: Bool

    init(store: ClipboardStore = ClipboardStore(), board: NSPasteboard = .general, isolated: Bool = false) {
        self.store = store
        self.board = board
        self.isolated = isolated
        history = store.load(limit: AppSettings.shared.clipboardLimit)
        lastChange = board.changeCount
    }

    /// Uygulama açılışında çağrılır.
    func start() {
        settings.$clipboardEnabled.removeDuplicates().sink { [weak self] on in self?.setRunning(on) }.store(in: &bag)
        settings.$clipboardLimit.removeDuplicates().sink { [weak self] limit in self?.applyLimit(limit) }.store(in: &bag)
        settings.$clipboardHotKey.removeDuplicates().sink { [weak self] key in self?.registerHotKey(key) }.store(in: &bag)
    }

    private func setRunning(_ on: Bool) {
        timer?.invalidate()
        timer = nil
        if on {
            lastChange = board.changeCount // açılmadan önce kopyalanan kaydedilmez
            let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.poll() } }
            t.tolerance = 0.2
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
        registerHotKey(settings.clipboardHotKey)
    }

    private func registerHotKey(_ key: HotKey) {
        guard !isolated else { return }
        guard settings.clipboardEnabled else {
            GlobalHotKeys.shared.unregister(id: Self.hotKeyID)
            hotKeyConflict = false
            return
        }
        hotKeyConflict = !GlobalHotKeys.shared.register(id: Self.hotKeyID, key) { ClipboardPanelController.shared.toggle() }
    }

    func poll() {
        let change = board.changeCount
        guard change != lastChange else { return }
        lastChange = change
        capture()
    }

    private func capture() {
        let types = (board.types ?? []).map(\.rawValue)
        let front = NSWorkspace.shared.frontmostApplication
        // Kendi yazdığımız içerik (geçmişten yapıştırma) zaten listede; yeniden kaydedilmez, yalnızca öne alınır.
        if types.contains(Self.ownType.rawValue) { return }
        if let reason = ClipboardPrivacy.reasonToSkip(types: types, sourceBundleID: isolated ? nil : front?.bundleIdentifier,
                                                      ignoredApps: Set(settings.clipboardIgnoredApps),
                                                      secureInput: !isolated && IsSecureEventInputEnabled()) {
            note(reason, app: front?.localizedName)
            return
        }
        let (content, reason) = ClipboardIO.read(board, includeImages: settings.clipboardImages)
        guard let content else {
            if let reason { note(reason, app: front?.localizedName) }
            return
        }
        do {
            let item = try store.makeItem(content, sourceApp: isolated ? "Test" : front?.localizedName,
                                          sourceBundleID: isolated ? nil : front?.bundleIdentifier)
            let removed = history.add(item)
            store.deleteFiles(of: removed, keeping: history)
            lastSkip = nil
            scheduleSave()
        } catch {
            lastSkip = "Kaydedilemedi: \(error.localizedDescription)"
        }
    }

    private func note(_ reason: ClipboardPrivacy.Reason, app: String?) {
        switch reason {
        case .concealed: lastSkip = "Gizli olarak işaretlenmiş bir kopyalama kaydedilmedi\(app.map { " (\($0))" } ?? "")."
        case .ignoredApp: lastSkip = "\(app ?? "Hariç tutulan uygulama") kaydedilmeyenler listesinde."
        case .secureInput: lastSkip = "Şifre alanı açıkken yapılan kopyalama kaydedilmedi."
        case .tooLarge: lastSkip = "Çok büyük içerik kaydedilmedi."
        case .empty: break
        }
    }

    /// Kendi yazdığımız içeriği ayırt eden işaret.
    static let ownType = NSPasteboard.PasteboardType("local.mysettings.clipboard-history")

    // MARK: Eylemler

    /// Kaydı panoya koyar; `paste` ise öndeki uygulamaya ⌘V gönderir (Erişilebilirlik izni gerekir).
    /// Dönüş: yapıştırıldı mı (yoksa yalnızca kopyalandı).
    @discardableResult
    func use(_ item: ClipItem, paste: Bool, plainText: Bool = false) -> Bool {
        guard ClipboardIO.write(item, imageURL: store.imageURL(item), to: board, plainText: plainText) else { return false }
        board.addTypes([Self.ownType], owner: nil)
        board.setData(Data(), forType: Self.ownType)
        lastChange = board.changeCount
        history.touch(item.id)
        scheduleSave()
        guard paste, !isolated, AXIsProcessTrusted() else { return false }
        // Panel kapanıp odak önceki uygulamaya geçsin diye kısa bekleme.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            let source = CGEventSource(stateID: .combinedSessionState)
            let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true)
            let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
            down?.flags = .maskCommand; up?.flags = .maskCommand
            down?.post(tap: .cgAnnotatedSessionEventTap)
            up?.post(tap: .cgAnnotatedSessionEventTap)
        }
        return true
    }

    func togglePin(_ item: ClipItem) {
        history.togglePin(item.id)
        store.deleteFiles(of: history.trim(), keeping: history)
        scheduleSave()
    }

    func remove(_ item: ClipItem) {
        if let removed = history.remove(item.id) { store.deleteFiles(of: [removed], keeping: history) }
        scheduleSave()
    }

    func clear(keepPinned: Bool) {
        let removed = history.clear(keepPinned: keepPinned)
        if history.items.isEmpty { store.wipe() } else { store.deleteFiles(of: removed, keeping: history) }
        saveNow()
    }

    private func applyLimit(_ limit: Int) {
        let removed = history.setLimit(limit)
        guard !removed.isEmpty else { return }
        store.deleteFiles(of: removed, keeping: history)
        scheduleSave()
    }

    func imageURL(_ item: ClipItem) -> URL? { store.imageURL(item) }

    private func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.saveNow() } }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    func saveNow() {
        saveWork?.cancel()
        saveWork = nil
        if history.items.isEmpty { store.wipe(); return }
        do { try store.save(history) } catch { lastSkip = "Geçmiş kaydedilemedi: \(error.localizedDescription)" }
    }
}
