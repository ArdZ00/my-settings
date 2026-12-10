import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Genel klavye kısayolu (tuş kodu + değiştiriciler). İzin gerektirmez (Carbon RegisterEventHotKey).
struct HotKey: Equatable {
    var keyCode: UInt32
    var modifiers: NSEvent.ModifierFlags
    /// Gösterilecek tuş adı (klavye düzenine göre kayıt anında alınır).
    var key: String

    static let optionV = HotKey(keyCode: UInt32(kVK_ANSI_V), modifiers: .option, key: "V")
    static let optionSpace = HotKey(keyCode: UInt32(kVK_Space), modifiers: .option, key: "Space")

    var storage: [String: Any] { ["code": Int(keyCode), "mods": Int(modifiers.rawValue), "key": key] }

    init(keyCode: UInt32, modifiers: NSEvent.ModifierFlags, key: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers.intersection([.command, .option, .control, .shift])
        self.key = key
    }

    init?(storage: [String: Any]?) {
        guard let s = storage, let code = s["code"] as? Int, let mods = s["mods"] as? Int, let key = s["key"] as? String else { return nil }
        self.init(keyCode: UInt32(code), modifiers: NSEvent.ModifierFlags(rawValue: UInt(mods)), key: key)
    }

    var title: String {
        var s = ""
        if modifiers.contains(.control) { s += "⌃" }
        if modifiers.contains(.option) { s += "⌥" }
        if modifiers.contains(.shift) { s += "⇧" }
        if modifiers.contains(.command) { s += "⌘" }
        return s + (key == "Space" ? "Boşluk" : key)
    }

    var carbonModifiers: UInt32 {
        var m: UInt32 = 0
        if modifiers.contains(.command) { m |= UInt32(cmdKey) }
        if modifiers.contains(.option) { m |= UInt32(optionKey) }
        if modifiers.contains(.control) { m |= UInt32(controlKey) }
        if modifiers.contains(.shift) { m |= UInt32(shiftKey) }
        return m
    }

    static func keyName(_ event: NSEvent) -> String {
        switch Int(event.keyCode) {
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Delete: return "⌫"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        default:
            let functionKeys = [kVK_F1: 1, kVK_F2: 2, kVK_F3: 3, kVK_F4: 4, kVK_F5: 5, kVK_F6: 6, kVK_F7: 7, kVK_F8: 8,
                                kVK_F9: 9, kVK_F10: 10, kVK_F11: 11, kVK_F12: 12]
            if let n = functionKeys[Int(event.keyCode)] { return "F\(n)" }
            return (event.charactersIgnoringModifiers ?? "?").uppercased(with: Locale(identifier: "tr_TR"))
        }
    }
}

/// Uygulama genelindeki kısayolları kaydeder.
@MainActor final class GlobalHotKeys {
    static let shared = GlobalHotKeys()
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var actions: [UInt32: () -> Void] = [:]
    private var handlerInstalled = false

    /// `false`: kısayol başka bir uygulamada kullanılıyor.
    @discardableResult
    func register(id: UInt32, _ hotKey: HotKey?, action: @escaping () -> Void) -> Bool {
        unregister(id: id)
        guard let hotKey else { return true }
        installHandler()
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(hotKey.keyCode, hotKey.carbonModifiers, EventHotKeyID(signature: OSType(0x4D595354), id: id),
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return false }
        refs[id] = ref
        actions[id] = action
        return true
    }

    func unregister(id: UInt32) {
        if let ref = refs.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
        actions[id] = nil
    }

    private func installHandler() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &id)
            let key = id.id
            DispatchQueue.main.async { MainActor.assumeIsolated { GlobalHotKeys.shared.actions[key]?() } }
            return noErr
        }, 1, &spec, nil, nil)
    }
}

/// Ayarlarda kısayol kaydedici: tıklayın, yeni tuş bileşimine basın (Esc vazgeçer).
struct HotKeyRecorder: View {
    @Binding var hotKey: HotKey
    var defaultKey: HotKey
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: 6) {
            Button(recording ? "Tuşlara basın…" : hotKey.title) { recording ? stop() : start() }
                .frame(minWidth: 110)
            if hotKey != defaultKey {
                Button { hotKey = defaultKey } label: { Image(systemName: "arrow.uturn.backward") }
                    .buttonStyle(.borderless)
                    .help("Varsayılana dön (\(defaultKey.title))")
            }
        }
        .onDisappear { stop() }
    }

    private func start() {
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(kVK_Escape) { stop(); return nil }
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
            // En az bir ⌘/⌥/⌃ gerekir; yalnız harf veya ⇧+harf yazmayı bozar.
            guard !mods.intersection([.command, .option, .control]).isEmpty else { NSSound.beep(); return nil }
            hotKey = HotKey(keyCode: UInt32(event.keyCode), modifiers: mods, key: HotKey.keyName(event))
            stop()
            return nil
        }
    }

    private func stop() {
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
