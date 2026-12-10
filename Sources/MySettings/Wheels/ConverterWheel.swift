// Dönüştürme ve araçlar çarkı. Yapı Nashi'nin Wheel.swift dosyasından (MIT,
// github.com/orkunisitmak/nashi-app) uyarlandı; Finder dosyaları için sadeleştirildi.
import AppKit
import NashiCore

enum WheelMode {
    case convert, tools
}

struct WheelItem {
    let title: String
    var symbol: String? = nil
    /// Yaprak seçilince seçili dosyalarla çağrılır.
    let perform: @MainActor ([URL]) -> Void
}

final class WheelPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

// MARK: - Denetleyici

/// Çark panelini oluşturur, imlecin altında gösterir ve seçimi Converter'a iletir.
@MainActor final class ConverterWheelController {
    private let converter: Converter
    private var panel: NSPanel?
    private var wheel: ConverterWheelView?
    private var inputs: [URL] = []
    private var mode: WheelMode = .convert
    private var keyboardMode = false
    private var keyMonitor: Any?
    private var observers: [NSObjectProtocol] = []

    var isVisible: Bool { panel?.isVisible == true }

    init(converter: Converter) {
        self.converter = converter
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: NSApp, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in if self?.keyboardMode == true { self?.hide() } }
        })
    }

    /// - Parameter keyboard: true ise çark klavyeyle kullanılır (ok tuşları + Enter);
    ///   false ise sürükleme sırasında açılmıştır ve dosya bir yaprağa bırakılır.
    /// Çark zaten açıksa yalnızca yaprakları günceller (ör. sürüklerken tuş değişti).
    func show(inputs: [URL], mode: WheelMode, at point: NSPoint, keyboard: Bool = false) {
        guard !inputs.isEmpty, !converter.working else { return }
        WheelFeedback.shared.prepare()
        self.inputs = inputs
        self.mode = mode
        keyboardMode = keyboard

        let items: [WheelItem]
        switch mode {
        case .convert:
            let converter = self.converter
            items = converter.formats(for: inputs).map { format in
                WheelItem(title: format == "gz" ? "GZIP" : format.uppercased()) { converter.convert($0, to: format) }
            }
        case .tools:
            items = WheelToolRegistry.tools(for: inputs).map { tool in
                WheelItem(title: tool.title, symbol: tool.symbol, perform: tool.run)
            }
        }

        let wasVisible = isVisible
        if panel == nil { makePanel() }
        guard let panel, let wheel else { return }

        wheel.mode = mode
        wheel.items = items
        wheel.inputs = inputs
        wheel.selected = keyboard ? (items.isEmpty ? nil : 0) : nil

        if !wasVisible {
            let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
            let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let size = panel.frame.size
            let x = min(max(visible.minX + 4, point.x - size.width / 2), visible.maxX - size.width - 4)
            let y = min(max(visible.minY + 4, point.y - size.height / 2), visible.maxY - size.height - 4)
            panel.setFrameOrigin(NSPoint(x: x, y: y))

            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                panel.alphaValue = 1
                panel.orderFrontRegardless()
            } else {
                panel.alphaValue = 0
                panel.orderFrontRegardless()
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.13
                    panel.animator().alphaValue = 1
                }
            }
        }
        wheel.needsDisplay = true

        if keyboard {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKey()
            panel.makeFirstResponder(wheel)
        }
        if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.isVisible else { return event }
                self.wheel?.keyDown(with: event)
                return nil
            }
        }
    }

    func hide() {
        keyboardMode = false
        panel?.orderOut(nil)
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    /// Fare bırakıldı: sürükleme modundaysa çarkı kapat.
    func endDrag() {
        if !keyboardMode { hide() }
    }

    private func apply(_ item: WheelItem) {
        let selectedInputs = inputs
        hide()
        item.perform(selectedInputs)
    }

    private func makePanel() {
        let size: CGFloat = 320
        let p = WheelPanel(contentRect: NSRect(x: 0, y: 0, width: size, height: size),
                           styleMask: [.borderless, .nonactivatingPanel],
                           backing: .buffered, defer: false)
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = false
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.hidesOnDeactivate = false

        let effect = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: size, height: size))
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = size / 2
        effect.layer?.masksToBounds = true

        let view = ConverterWheelView(frame: effect.bounds)
        view.autoresizingMask = [.width, .height]
        view.onSelect = { [weak self] item in self?.apply(item) }
        view.onCancel = { [weak self] in self?.hide() }
        view.onDragInputs = { [weak self] urls in
            guard let self else { return }
            self.show(inputs: urls, mode: self.mode, at: NSEvent.mouseLocation, keyboard: self.keyboardMode)
        }
        effect.addSubview(view)
        p.contentView = effect

        observers.append(NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: p, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in if self?.keyboardMode == true { self?.hide() } }
        })

        panel = p
        wheel = view
    }
}

// MARK: - Çizim ve etkileşim

final class ConverterWheelView: NSView {
    var items: [WheelItem] = [] { didSet { labelLayouts.removeAll(); needsDisplay = true } }
    var inputs: [URL] = []
    var mode: WheelMode = .convert
    var selected: Int? {
        didSet {
            guard oldValue != selected else { return }
            needsDisplay = true
            if selected != nil { WheelFeedback.shared.selectionChanged() }
        }
    }
    var onSelect: ((WheelItem) -> Void)?
    var onCancel: (() -> Void)?
    var onDragInputs: (([URL]) -> Void)?

    private var labelLayouts: [Int: WheelLabelLayout.Content] = [:]
    private var labelBounds = NSRect.zero
    private var tracking: NSTrackingArea?

    override var acceptsFirstResponder: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
        setAccessibilityRole(.group)
        setAccessibilityLabel("Dönüştürme çarkı")
    }
    required init?(coder: NSCoder) { fatalError() }

    private var geometry: WheelGeometry { WheelGeometry(bounds: bounds, count: items.count) }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.activeAlways, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
                                  owner: self)
        addTrackingArea(area)
        tracking = area
        super.updateTrackingAreas()
    }

    override func draw(_ dirtyRect: NSRect) {
        if labelBounds != bounds { labelLayouts.removeAll(); labelBounds = bounds }
        let geometry = self.geometry
        let scale = geometry.scale

        let backdrop = NSBezierPath(ovalIn: bounds.insetBy(dx: bounds.width * 0.035, dy: bounds.height * 0.035))
        NSColor.windowBackgroundColor.withAlphaComponent(0.22).setFill()
        backdrop.fill()
        NSColor.gray.withAlphaComponent(0.17).setStroke()
        backdrop.lineWidth = 0.7
        backdrop.stroke()

        let accent = NSColor.controlAccentColor
        for (i, item) in items.enumerated() {
            let path = geometry.petal(i)
            if selected == i,
               let gradient = NSGradient(starting: accent.blended(withFraction: 0.15, of: .white) ?? accent,
                                         ending: accent) {
                gradient.draw(in: path, angle: 80)
            } else {
                NSColor.controlBackgroundColor.withAlphaComponent(0.88).setFill()
                path.fill()
            }
            NSColor.gray.withAlphaComponent(0.24).setStroke()
            path.lineWidth = 0.7
            path.stroke()

            let foreground: NSColor = selected == i ? .white : .labelColor
            let symbol = item.symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: item.title) }
            let base = NSFont.systemFont(ofSize: (symbol == nil ? 13 : 9.5) * scale, weight: .semibold)
            let font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: base.pointSize) } ?? base
            let layout: WheelLabelLayout.Content
            if let cached = labelLayouts[i] {
                layout = cached
            } else {
                let title = symbol == nil ? item.title : item.title.uppercased(with: Locale(identifier: "tr_TR"))
                layout = WheelLabelLayout.fitted(title, font: font, color: .labelColor,
                                                 inside: path, centers: geometry.labelCenters(i),
                                                 maximumWidth: 84 * scale,
                                                 iconSize: symbol == nil ? nil : 20 * scale, scale: scale)
                labelLayouts[i] = layout
            }
            if let symbol, let slot = layout.iconRect {
                let image = symbol.withSymbolConfiguration(.init(paletteColors: [foreground])) ?? symbol
                let fit = min(slot.width / max(1, image.size.width), slot.height / max(1, image.size.height))
                let size = NSSize(width: image.size.width * fit, height: image.size.height * fit)
                image.draw(in: NSRect(x: slot.midX - size.width / 2, y: slot.midY - size.height / 2,
                                      width: size.width, height: size.height))
            }
            WheelLabelLayout.draw(layout, color: foreground)
        }

        let disc = geometry.disc
        NSColor.controlBackgroundColor.setFill()
        disc.fill()

        let title: String
        if let selected, items.indices.contains(selected) {
            title = items[selected].title
        } else if items.isEmpty {
            title = mode == .tools ? "Bu dosya için\naraç yok" : "Desteklenen\nbiçim yok"
        } else {
            let action = mode == .tools ? "Araçlar" : "Dönüştür"
            title = inputs.count > 1 ? "\(inputs.count) dosya\n\(action)" : action
        }
        let center = WheelLabelLayout.fitted(title,
                                             font: NSFont.systemFont(ofSize: (items.isEmpty ? 10 : 11) * scale, weight: .semibold),
                                             color: .labelColor, inside: disc, centers: [geometry.center],
                                             maximumWidth: geometry.inner * 2 - 16 * scale, scale: scale)
        WheelLabelLayout.draw(center)
    }

    private func updateSelection(_ point: NSPoint) {
        let geometry = self.geometry
        selected = items.indices.first { geometry.petal($0).contains(point) }
    }

    // Fare
    override func mouseMoved(with event: NSEvent) { updateSelection(convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { selected = nil }
    override func mouseDown(with event: NSEvent) {
        updateSelection(convert(event.locationInWindow, from: nil))
        if let selected { onSelect?(items[selected]) } else { onCancel?() }
    }
    override func scrollWheel(with event: NSEvent) { onCancel?() }

    // Klavye: oklar gezinir, Enter/Space seçer, Esc/Tab kapatır.
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53, 48: onCancel?()
        case 123, 126: if !items.isEmpty { selected = ((selected ?? 0) - 1 + items.count) % items.count }
        case 124, 125: if !items.isEmpty { selected = ((selected ?? -1) + 1) % items.count }
        case 36, 49: if !event.isARepeat, let selected { onSelect?(items[selected]) }
        default: break
        }
    }

    // Sürükle-bırak: dosya bir yaprağa bırakılınca o biçime dönüştürülür.
    private func incoming(_ sender: NSDraggingInfo) -> Bool {
        let urls = Self.fileURLs(from: sender.draggingPasteboard)
        guard !urls.isEmpty else { return false }
        if urls != inputs { onDragInputs?(urls) }
        guard urls == inputs else { selected = nil; return false }
        updateSelection(convert(sender.draggingLocation, from: nil))
        return true
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { incoming(sender) ? .copy : [] }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { incoming(sender) ? .copy : [] }
    override func draggingExited(_ sender: NSDraggingInfo?) { selected = nil }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { selected != nil }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard incoming(sender), let selected, items.indices.contains(selected) else { onCancel?(); return false }
        onSelect?(items[selected])
        return true
    }
    override func concludeDragOperation(_ sender: NSDraggingInfo?) { onCancel?() }

    static func fileURLs(from board: NSPasteboard) -> [URL] {
        guard board.types?.contains(.fileURL) == true else { return [] }
        return board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
}

// MARK: - Sürükleme algılama

/// Finder'dan dosya sürüklenirken seçilen tuşa basılınca ilgili çarkı açar;
/// sürüklerken tuş değişirse çark diğer moda geçer.
/// Erişilebilirlik izni gerektirmez: fare/tuş durumunu ve sürükleme panosunu yoklar.
@MainActor final class ConverterDragMonitor {
    private var timer: Timer?
    private var shown = false
    private var lastMode: WheelMode?
    private var downOrigin = NSPoint.zero
    private var session = DragPasteboardSession()
    private let settings = AppSettings.shared
    private let onActivate: ([URL], WheelMode, NSPoint) -> Void
    private let onEnd: () -> Void

    init(onActivate: @escaping ([URL], WheelMode, NSPoint) -> Void, onEnd: @escaping () -> Void) {
        self.onActivate = onActivate
        self.onEnd = onEnd
        let timer = Timer(timeInterval: 0.025, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        let down = NSEvent.pressedMouseButtons & 1 != 0
            || CGEventSource.buttonState(.combinedSessionState, button: .left)
        let board = NSPasteboard(name: .drag)
        let fresh = session.containsFreshDrag(isDown: down, changeCount: board.changeCount,
                                              now: ProcessInfo.processInfo.systemUptime)
        guard down, settings.converterEnabled || settings.toolsEnabled else {
            if shown { onEnd() }
            shown = false
            lastMode = nil
            downOrigin = NSEvent.mouseLocation
            return
        }
        let point = NSEvent.mouseLocation
        guard fresh, hypot(point.x - downOrigin.x, point.y - downOrigin.y) > 4 else { return }

        let globalFlags = NSEvent.ModifierFlags(rawValue: UInt(CGEventSource.flagsState(.combinedSessionState).rawValue))
        let flags = NSEvent.modifierFlags.union(globalFlags).intersection([.shift, .command, .control, .option])
        guard let mode = mode(for: flags), !shown || mode != lastMode else { return }

        let urls = ConverterWheelView.fileURLs(from: board)
        guard !urls.isEmpty else { return }
        shown = true
        lastMode = mode
        onActivate(urls, mode, point)
    }

    private func mode(for flags: NSEvent.ModifierFlags) -> WheelMode? {
        if settings.converterEnabled, flags == settings.converterModifier.flags { return .convert }
        if settings.toolsEnabled, flags == settings.toolsModifier.flags { return .tools }
        return nil
    }
}
