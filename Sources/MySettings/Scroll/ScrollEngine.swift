import AppKit
import ApplicationServices

enum ScrollSource: String {
    case none = "—"
    case mouse = "Fare"
    case trackpad = "Trackpad"
}

/// Sistemdeki kaydırma olaylarını bir CGEventTap ile yakalar ve klasik fare
/// tekerinden gelenlerin yönünü çevirir. Trackpad olaylarına dokunmaz.
final class ScrollEngine: ObservableObject {
    static let shared = ScrollEngine()

    @Published private(set) var hasPermission = false
    @Published private(set) var isRunning = false
    @Published private(set) var lastSource: ScrollSource = .none

    private let settings = AppSettings.shared
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var permissionTimer: Timer?

    private init() {}

    func start() {
        refresh()
        // İzin verildiğinde/geri alındığında yeniden başlatmaya gerek kalmasın.
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    private func refresh() {
        let trusted = AXIsProcessTrusted()
        if trusted != hasPermission { hasPermission = trusted }
        if trusted, tap == nil { installTap() }
        if !trusted, tap != nil { removeTap() }
    }

    /// Sistem izin penceresini gösterir ve Erişilebilirlik ayarlarını açar.
    func requestPermission() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        openAccessibilitySettings()
    }

    func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Event tap

    private func installTap() {
        let mask = CGEventMask(1 << CGEventType.scrollWheel.rawValue)
        guard let newTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: scrollTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, newTap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: newTap, enable: true)
        tap = newTap
        runLoopSource = source
        isRunning = true
    }

    private func removeTap() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes) }
        tap = nil
        runLoopSource = nil
        isRunning = false
    }

    /// Ana iş parçacığında (main run loop) çağrılır.
    fileprivate func handle(type: CGEventType, event: CGEvent) -> CGEvent {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return event
        }
        guard type == .scrollWheel else { return event }

        // Klasik fare tekeri: 0, trackpad (ve Magic Mouse): 1
        let isContinuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
        let source: ScrollSource = isContinuous ? .trackpad : .mouse
        if source != lastSource { lastSource = source }

        guard settings.enabled, source == .mouse else { return event }

        if settings.reverseVertical {
            Self.negate(event,
                        int: [.scrollWheelEventDeltaAxis1, .scrollWheelEventPointDeltaAxis1],
                        fixed: .scrollWheelEventFixedPtDeltaAxis1)
        }
        if settings.reverseHorizontal {
            Self.negate(event,
                        int: [.scrollWheelEventDeltaAxis2, .scrollWheelEventPointDeltaAxis2],
                        fixed: .scrollWheelEventFixedPtDeltaAxis2)
        }
        return event
    }

    /// Önemli: Bir delta alanını yazmak diğerlerini de otomatik günceller.
    /// Bu yüzden önce tüm özgün değerler okunur, sonra hepsi birlikte yazılır.
    private static func negate(_ event: CGEvent, int fields: [CGEventField], fixed: CGEventField) {
        let intValues = fields.map { event.getIntegerValueField($0) }
        let fixedValue = event.getDoubleValueField(fixed)
        for (field, value) in zip(fields, intValues) {
            event.setIntegerValueField(field, value: -value)
        }
        event.setDoubleValueField(fixed, value: -fixedValue)
    }
}

private func scrollTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let engine = Unmanaged<ScrollEngine>.fromOpaque(refcon).takeUnretainedValue()
    return Unmanaged.passUnretained(engine.handle(type: type, event: event))
}
