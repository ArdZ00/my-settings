import AppKit
import SwiftUI
import MySettingsKit

/// Odağı öndeki uygulamadan almadan klavye girişi alabilen panel (Spotlight gibi).
final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor final class ClipboardPanelController: NSObject, NSWindowDelegate {
    static let shared = ClipboardPanelController()
    private var panel: KeyPanel?
    let state = ClipboardPanelState()
    var manager: ClipboardManager = .shared

    var isVisible: Bool { panel?.isVisible == true }

    func toggle() { isVisible ? hide() : show() }

    func show() {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        state.query = ""
        state.selection = manager.history.items.first?.id
        state.message = nil
        state.focusToken = UUID()
        // Farenin bulunduğu ekranın üst üçte birine, ortaya.
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
        let size = panel.frame.size
        let f = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(x: f.midX - size.width / 2, y: f.maxY - f.height / 3 - size.height / 2 + 120))
        panel.makeKeyAndOrderFront(nil)
        // Odak, pencere anahtar olduktan sonra arama kutusuna verilir (önce verilirse yok sayılır).
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panel else { return }
            self.state.focusToken = UUID()
            if !(panel.firstResponder is NSTextView), let field = Self.firstTextField(in: panel.contentView) {
                panel.makeFirstResponder(field)
            }
        }
    }

    private static func firstTextField(in view: NSView?) -> NSTextField? {
        guard let view else { return nil }
        if let field = view as? NSTextField, field.isEditable { return field }
        for sub in view.subviews { if let found = firstTextField(in: sub) { return found } }
        return nil
    }

    func hide() {
        panel?.orderOut(nil)
    }

    func windowDidResignKey(_ notification: Notification) { hide() }

    private func makePanel() -> KeyPanel {
        let panel = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 500),
                             styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView, .resizable],
                             backing: .buffered, defer: false)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.minSize = NSSize(width: 420, height: 320)
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.delegate = self
        let root = ClipboardPanelView(manager: manager, state: state) { [weak self] in self?.hide() }
            .environmentObject(AppSettings.shared)
        panel.contentView = NSHostingView(rootView: root)
        return panel
    }
}

@MainActor final class ClipboardPanelState: ObservableObject {
    @Published var query = ""
    @Published var selection: UUID?
    @Published var message: String?
    @Published var focusToken = UUID()
}

struct ClipboardPanelView: View {
    @ObservedObject var manager: ClipboardManager
    @ObservedObject var state: ClipboardPanelState
    @EnvironmentObject private var settings: AppSettings
    let close: () -> Void
    @FocusState private var searchFocused: Bool
    @Environment(\.openSettings) private var openSettings

    private var results: [ClipItem] { manager.history.search(state.query) }
    private var ordered: [ClipItem] { results.filter(\.pinned) + results.filter { !$0.pinned } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Pano geçmişinde ara", text: $state.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 17))
                    .focused($searchFocused)
                    .onSubmit { choose(paste: settings.clipboardPasteOnSelect, plain: false) }
                    .onKeyPress(keys: [.upArrow, .downArrow, .escape, .return, .delete], phases: .down) { press in handle(press) }
                    .onKeyPress(phases: .down) { press in handleCommand(press) }
                if !settings.clipboardEnabled {
                    Text("Kayıt kapalı").font(.caption).padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.orange.opacity(0.2), in: Capsule())
                }
            }
            .padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 10)
            Divider()

            if ordered.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "list.clipboard").font(.system(size: 34)).foregroundStyle(.secondary)
                    Text(state.query.isEmpty ? "Pano geçmişi boş. Kopyaladıklarınız burada görünür." : "Sonuç yok")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    List(selection: $state.selection) {
                        let pinned = ordered.filter(\.pinned)
                        if !pinned.isEmpty {
                            Section("Sabitlenenler") { rows(pinned, offset: 0) }
                        }
                        Section(pinned.isEmpty ? "" : "Son kopyalananlar") { rows(ordered.filter { !$0.pinned }, offset: pinned.count) }
                    }
                    .listStyle(.inset)
                    .scrollContentBackground(.hidden)
                    .onChange(of: state.selection) { _, id in if let id { withAnimation(nil) { proxy.scrollTo(id) } } }
                    .contextMenu(forSelectionType: UUID.self) { ids in
                        if let id = ids.first, let item = manager.history.items.first(where: { $0.id == id }) {
                            Button("Yapıştır") { use(item, paste: true, plain: false) }
                            if item.kind == .text, item.rtf != nil { Button("Düz metin olarak yapıştır") { use(item, paste: true, plain: true) } }
                            Button("Yalnızca kopyala") { use(item, paste: false, plain: false) }
                            Divider()
                            Button(item.pinned ? "Sabitlemeyi kaldır" : "Sabitle") { manager.togglePin(item) }
                            Button("Sil", role: .destructive) { manager.remove(item) }
                        }
                    } primaryAction: { ids in
                        if let id = ids.first, let item = manager.history.items.first(where: { $0.id == id }) {
                            use(item, paste: settings.clipboardPasteOnSelect, plain: false)
                        }
                    }
                }
            }

            Divider()
            HStack(spacing: 12) {
                if let message = state.message {
                    Text(message).foregroundStyle(.orange)
                } else {
                    Text("↩ \(settings.clipboardPasteOnSelect ? "yapıştır" : "kopyala")  ⇧↩ düz metin  ⌘1–9 hızlı seçim  ⌘P sabitle  ⌘⌫ sil  esc kapat")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button { close(); SettingsRouter.shared.tab = "clipboard"; NSApp.activate(ignoringOtherApps: true); openSettings() } label: { Image(systemName: "gearshape") }
                    .buttonStyle(.borderless)
                    .help("Pano ayarları")
            }
            .font(.caption)
            .lineLimit(1)
            .padding(.horizontal, 14).padding(.vertical, 8)
        }
        .background(.regularMaterial)
        .onChange(of: state.focusToken) { _, _ in searchFocused = true }
        .onAppear { searchFocused = true }
        .onChange(of: state.query) { _, _ in state.selection = ordered.first?.id }
    }

    @ViewBuilder private func rows(_ items: [ClipItem], offset: Int) -> some View {
        ForEach(Array(items.enumerated()), id: \.element.id) { n, item in
            ClipRow(item: item, number: offset + n < 9 ? offset + n + 1 : nil, imageURL: manager.imageURL(item))
                .tag(item.id)
                .id(item.id)
        }
    }

    private var selectedItem: ClipItem? {
        guard let id = state.selection else { return ordered.first }
        return manager.history.items.first { $0.id == id }
    }

    private func handle(_ press: KeyPress) -> KeyPress.Result {
        switch press.key {
        case .escape: close(); return .handled
        case .upArrow, .downArrow:
            let ids = ordered.map(\.id)
            guard !ids.isEmpty else { return .handled }
            let current = state.selection.flatMap { ids.firstIndex(of: $0) } ?? -1
            let next = press.key == .upArrow ? max(0, current - 1) : min(ids.count - 1, current + 1)
            state.selection = ids[next]
            return .handled
        case .return:
            choose(paste: settings.clipboardPasteOnSelect, plain: press.modifiers.contains(.shift))
            return .handled
        case .delete where press.modifiers.contains(.command):
            if let item = selectedItem { removeKeepingPosition(item) }
            return .handled
        default: return .ignored
        }
    }

    private func handleCommand(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.contains(.command) else { return .ignored }
        let ch = press.characters.lowercased()
        if let n = Int(ch), (1...9).contains(n) {
            if n - 1 < ordered.count { use(ordered[n - 1], paste: settings.clipboardPasteOnSelect, plain: false) }
            return .handled
        }
        if ch == "p", let item = selectedItem { manager.togglePin(item); return .handled }
        return .ignored
    }

    private func removeKeepingPosition(_ item: ClipItem) {
        let ids = ordered.map(\.id)
        let index = ids.firstIndex(of: item.id) ?? 0
        manager.remove(item)
        let rest = ordered
        state.selection = rest.isEmpty ? nil : rest[min(index, rest.count - 1)].id
    }

    private func choose(paste: Bool, plain: Bool) {
        guard let item = selectedItem else { return }
        use(item, paste: paste, plain: plain)
    }

    private func use(_ item: ClipItem, paste: Bool, plain: Bool) {
        close()
        let pasted = manager.use(item, paste: paste, plainText: plain)
        if paste && !pasted && !manager.isolated {
            // İzin yoksa yalnızca kopyalandı: kullanıcıya bir kez söyle.
            NSSound(named: "Tink")?.play()
        }
    }
}

struct ClipRow: View {
    let item: ClipItem
    let number: Int?
    let imageURL: URL?

    var body: some View {
        HStack(spacing: 10) {
            leading
                .frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title.isEmpty ? "(boş metin)" : item.title)
                    .lineLimit(2)
                    .font(.system(size: 13))
                HStack(spacing: 6) {
                    if item.pinned { Image(systemName: "pin.fill").foregroundStyle(.orange) }
                    if let app = item.sourceApp { Text(app) }
                    Text(item.date, format: .relative(presentation: .named))
                    if item.kind == .text, let n = item.text?.count, n > 120 { Text("\(n) karakter") }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if let number {
                Text("⌘\(number)").font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
        .help(item.kind == .text ? String((item.text ?? "").prefix(1500)) : item.title)
    }

    @ViewBuilder private var leading: some View {
        switch item.kind {
        case .image:
            if let url = imageURL, let image = ThumbnailCache.shared.image(url) {
                Image(nsImage: image).resizable().scaledToFill()
                    .frame(width: 34, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(.separator))
            } else {
                Image(systemName: "photo").font(.title2).foregroundStyle(.secondary)
            }
        case .files:
            if let first = item.files?.first {
                Image(nsImage: NSWorkspace.shared.icon(forFile: first)).resizable().scaledToFit()
            }
        case .text:
            if let id = item.sourceBundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().scaledToFit().opacity(0.9)
            } else {
                Image(systemName: "text.alignleft").font(.title3).foregroundStyle(.secondary)
            }
        }
    }
}

/// Küçük resimler (her çizimde dosyadan okunmasın).
@MainActor final class ThumbnailCache {
    static let shared = ThumbnailCache()
    private let cache = NSCache<NSURL, NSImage>()

    func image(_ url: URL) -> NSImage? {
        if let hit = cache.object(forKey: url as NSURL) { return hit }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                        kCGImageSourceThumbnailMaxPixelSize: 96] as CFDictionary)
        else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        cache.setObject(image, forKey: url as NSURL)
        return image
    }
}
