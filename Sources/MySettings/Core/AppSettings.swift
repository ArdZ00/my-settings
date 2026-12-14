import AppKit
import MySettingsKit

/// Çarkı açan değiştirici tuş.
enum WheelModifier: String, CaseIterable, Identifiable {
    case shift, option, control, command
    var id: String { rawValue }
    var flags: NSEvent.ModifierFlags {
        switch self {
        case .shift: return .shift
        case .option: return .option
        case .control: return .control
        case .command: return .command
        }
    }
    var title: String {
        switch self {
        case .shift: return "⇧ Shift"
        case .option: return "⌥ Option"
        case .control: return "⌃ Control"
        case .command: return "⌘ Command"
        }
    }
}

/// Kalıcı kullanıcı ayarları (UserDefaults). Yeni bir ayar eklemek için
/// buraya bir @Published özellik + varsayılan değer eklemek yeterli.
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private let defaults = UserDefaults.standard

    // MARK: Kaydırma
    /// Ana anahtar: fare kaydırmasını çevirme açık mı?
    @Published var enabled: Bool { didSet { defaults.set(enabled, forKey: Keys.enabled) } }
    /// Fare tekerinin dikey yönünü ters çevir.
    @Published var reverseVertical: Bool { didSet { defaults.set(reverseVertical, forKey: Keys.reverseVertical) } }
    /// Fare tekerinin yatay yönünü (Shift+teker, yatay teker) ters çevir.
    @Published var reverseHorizontal: Bool { didSet { defaults.set(reverseHorizontal, forKey: Keys.reverseHorizontal) } }

    // MARK: Dosya dönüştürücü
    /// Sürüklerken tuşla açılan dönüştürme çarkı açık mı?
    @Published var converterEnabled: Bool { didSet { defaults.set(converterEnabled, forKey: Keys.converterEnabled) } }
    /// Dönüştürme çarkını açan tuş. Araçlar çarkının tuşuyla çakışırsa ikisi yer değiştirir.
    @Published var converterModifier: WheelModifier {
        didSet {
            defaults.set(converterModifier.rawValue, forKey: Keys.converterModifier)
            if converterModifier == toolsModifier { toolsModifier = oldValue }
        }
    }
    /// Sürüklerken tuşla açılan araçlar çarkı açık mı?
    @Published var toolsEnabled: Bool { didSet { defaults.set(toolsEnabled, forKey: Keys.toolsEnabled) } }
    /// Araçlar çarkını açan tuş.
    @Published var toolsModifier: WheelModifier {
        didSet {
            defaults.set(toolsModifier.rawValue, forKey: Keys.toolsModifier)
            if toolsModifier == converterModifier { converterModifier = oldValue }
        }
    }
    /// Dönüşüm bitince sonucu Finder'da göster.
    @Published var revealOutputs: Bool { didSet { defaults.set(revealOutputs, forKey: Keys.revealOutputs) } }
    /// Çarkta yaprak değişince ses + titreşim (WheelFeedback bu anahtarı okur).
    @Published var wheelFeedback: Bool { didSet { defaults.set(wheelFeedback, forKey: Keys.wheelFeedback) } }

    /// Metin tanıma (OCR) dilleri, öncelik sırasıyla.
    @Published var ocrLanguages: [String] { didSet { defaults.set(ocrLanguages, forKey: Keys.ocrLanguages) } }

    // MARK: Pano geçmişi
    @Published var clipboardEnabled: Bool { didSet { defaults.set(clipboardEnabled, forKey: Keys.clipboardEnabled) } }
    /// Sabitlenmemiş en fazla kayıt.
    @Published var clipboardLimit: Int { didSet { defaults.set(clipboardLimit, forKey: Keys.clipboardLimit) } }
    @Published var clipboardImages: Bool { didSet { defaults.set(clipboardImages, forKey: Keys.clipboardImages) } }
    /// Seçince doğrudan öndeki uygulamaya yapıştır (Erişilebilirlik izni gerekir); kapalıysa yalnızca kopyalar.
    @Published var clipboardPasteOnSelect: Bool { didSet { defaults.set(clipboardPasteOnSelect, forKey: Keys.clipboardPasteOnSelect) } }
    /// Hiç kaydedilmeyen uygulamalar (paket kimliği).
    @Published var clipboardIgnoredApps: [String] { didSet { defaults.set(clipboardIgnoredApps, forKey: Keys.clipboardIgnoredApps) } }
    @Published var clipboardHotKey: HotKey { didSet { defaults.set(clipboardHotKey.storage, forKey: Keys.clipboardHotKey) } }

    /// Uygulama açılırken ana pencere gösterilsin mi? (Kapalıyken yalnızca menü çubuğunda başlar.)
    @Published var showMainWindowAtLaunch: Bool { didSet { defaults.set(showMainWindowAtLaunch, forKey: Keys.showMainWindowAtLaunch) } }

    /// İlk açılışta "oturum açılışında başlat" otomatik ayarlandı mı?
    var didInitialLoginSetup: Bool {
        get { defaults.bool(forKey: Keys.didInitialLoginSetup) }
        set { defaults.set(newValue, forKey: Keys.didInitialLoginSetup) }
    }

    private enum Keys {
        static let enabled = "enabled"
        static let reverseVertical = "reverseVertical"
        static let reverseHorizontal = "reverseHorizontal"
        static let converterEnabled = "converterEnabled"
        static let converterModifier = "converterModifier"
        static let toolsEnabled = "toolsEnabled"
        static let toolsModifier = "toolsModifier"
        static let revealOutputs = "revealOutputs"
        static let wheelFeedback = "soundsAndHapticsEnabled"
        static let didInitialLoginSetup = "didInitialLoginSetup"
        static let ocrLanguages = "ocrLanguages"
        static let clipboardEnabled = "clipboardEnabled"
        static let clipboardLimit = "clipboardLimit"
        static let clipboardImages = "clipboardImages"
        static let clipboardPasteOnSelect = "clipboardPasteOnSelect"
        static let clipboardIgnoredApps = "clipboardIgnoredApps"
        static let clipboardHotKey = "clipboardHotKey"
        static let showMainWindowAtLaunch = "showMainWindowAtLaunch"
    }

    private init() {
        defaults.register(defaults: [
            Keys.enabled: true,
            Keys.reverseVertical: true,
            Keys.reverseHorizontal: true,
            Keys.converterEnabled: true,
            Keys.converterModifier: WheelModifier.shift.rawValue,
            Keys.toolsEnabled: true,
            Keys.toolsModifier: WheelModifier.command.rawValue,
            Keys.revealOutputs: true,
            Keys.wheelFeedback: true,
            Keys.ocrLanguages: ["tr-TR", "en-US"],
            Keys.clipboardEnabled: true,
            Keys.clipboardLimit: 100,
            Keys.clipboardImages: true,
            Keys.clipboardPasteOnSelect: true,
            Keys.clipboardIgnoredApps: ClipboardPrivacy.defaultIgnoredApps,
            Keys.clipboardHotKey: HotKey.optionV.storage,
            Keys.showMainWindowAtLaunch: true,
        ])
        showMainWindowAtLaunch = defaults.bool(forKey: Keys.showMainWindowAtLaunch)
        clipboardEnabled = defaults.bool(forKey: Keys.clipboardEnabled)
        clipboardLimit = max(10, defaults.integer(forKey: Keys.clipboardLimit))
        clipboardImages = defaults.bool(forKey: Keys.clipboardImages)
        clipboardPasteOnSelect = defaults.bool(forKey: Keys.clipboardPasteOnSelect)
        clipboardIgnoredApps = defaults.stringArray(forKey: Keys.clipboardIgnoredApps) ?? ClipboardPrivacy.defaultIgnoredApps
        clipboardHotKey = HotKey(storage: defaults.dictionary(forKey: Keys.clipboardHotKey)) ?? .optionV
        ocrLanguages = defaults.stringArray(forKey: Keys.ocrLanguages) ?? ["tr-TR", "en-US"]
        enabled = defaults.bool(forKey: Keys.enabled)
        reverseVertical = defaults.bool(forKey: Keys.reverseVertical)
        reverseHorizontal = defaults.bool(forKey: Keys.reverseHorizontal)
        converterEnabled = defaults.bool(forKey: Keys.converterEnabled)
        converterModifier = WheelModifier(rawValue: defaults.string(forKey: Keys.converterModifier) ?? "") ?? .shift
        toolsEnabled = defaults.bool(forKey: Keys.toolsEnabled)
        toolsModifier = WheelModifier(rawValue: defaults.string(forKey: Keys.toolsModifier) ?? "") ?? .command
        revealOutputs = defaults.bool(forKey: Keys.revealOutputs)
        wheelFeedback = defaults.bool(forKey: Keys.wheelFeedback)
    }
}
