import SwiftUI
import UniformTypeIdentifiers
import MySettingsKit

struct ClipboardSettingsTab: View {
    @EnvironmentObject private var settings: AppSettings
    @ObservedObject private var manager = ClipboardManager.shared
    @State private var usage: Int64 = 0
    @State private var trusted = AXIsProcessTrusted()

    var body: some View {
        Form {
            Section {
                Toggle("Pano geçmişini kaydet", isOn: $settings.clipboardEnabled)
                LabeledContent("Geçmişi aç") {
                    HStack {
                        HotKeyRecorder(hotKey: $settings.clipboardHotKey, defaultKey: .optionV)
                        Button("Şimdi aç") { ClipboardPanelController.shared.show() }
                    }
                }
                .disabled(!settings.clipboardEnabled)
                if manager.hotKeyConflict {
                    Text("\(settings.clipboardHotKey.title) başka bir uygulama tarafından kullanılıyor. Başka bir kısayol seçin.")
                        .font(.footnote).foregroundStyle(.orange)
                }
                Picker("Saklanacak kayıt", selection: $settings.clipboardLimit) {
                    ForEach([25, 50, 100, 200, 500], id: \.self) { Text("\($0)").tag($0) }
                }
                Toggle("Görselleri de sakla", isOn: $settings.clipboardImages)
                Toggle("Seçince yapıştır", isOn: $settings.clipboardPasteOnSelect)
                if settings.clipboardPasteOnSelect && !trusted {
                    Text("Yapıştırmak için Erişilebilirlik izni gerekir; izin yokken seçilen kayıt yalnızca panoya kopyalanır, ⌘V ile yapıştırırsınız.")
                        .font(.footnote).foregroundStyle(.orange)
                }
            } header: {
                Text("Pano geçmişi")
            } footer: {
                Text("Sabitlenen kayıtlar sınıra sayılmaz ve otomatik silinmez.")
                    .font(.footnote).foregroundStyle(.secondary)
            }

            Section {
                ForEach(visibleIgnored, id: \.self) { id in
                    HStack {
                        appIcon(id).frame(width: 18, height: 18)
                        Text(appName(id))
                        Spacer()
                        Button { settings.clipboardIgnoredApps.removeAll { $0 == id } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                    }
                }
                if hiddenIgnoredCount > 0 {
                    Text("Ayrıca bu Mac'te kurulu olmayan \(hiddenIgnoredCount) bilinen şifre yöneticisi")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Uygulama ekle…") { addApp() }
                    Spacer()
                    Button("Varsayılanlara dön") { settings.clipboardIgnoredApps = ClipboardPrivacy.defaultIgnoredApps }
                }
            } header: {
                Text("Kaydedilmeyen uygulamalar")
            } footer: {
                Text("Gizlilik: Şifre alanı açıkken yapılan ve şifre yöneticilerinin \"gizli\" diye işaretlediği kopyalamalar hiçbir zaman kaydedilmez. Geçmiş yalnızca bu Mac'te, yalnızca sizin okuyabileceğiniz bir klasörde tutulur, Time Machine yedeğine girmez ve hiçbir yere gönderilmez.")
                    .font(.footnote).foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Kayıt", value: "\(manager.history.items.count) (\(manager.history.pinned.count) sabit)")
                LabeledContent("Diskte", value: bytes(usage))
                if let skip = manager.lastSkip {
                    LabeledContent("Son atlanan") { Text(skip).foregroundStyle(.secondary).multilineTextAlignment(.trailing) }
                }
                HStack {
                    Button("Klasörü göster") { NSWorkspace.shared.activateFileViewerSelecting([manager.store.folder]) }
                        .disabled(!FileManager.default.fileExists(atPath: manager.store.folder.path))
                    Spacer()
                    Button("Geçmişi temizle…", role: .destructive) { confirmClear() }
                        .disabled(manager.history.items.isEmpty)
                }
            } header: {
                Text("Depolama")
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { usage = manager.store.diskUsage(); trusted = AXIsProcessTrusted() }
        .onChange(of: manager.history) { _, _ in usage = manager.store.diskUsage() }
    }

    /// Kurulu olanlar ve kullanıcının eklediği her şey; kurulu olmayan varsayılanlar gizli ama etkin.
    private var visibleIgnored: [String] {
        settings.clipboardIgnoredApps.filter {
            !ClipboardPrivacy.defaultIgnoredApps.contains($0) || NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil
        }
    }
    private var hiddenIgnoredCount: Int { settings.clipboardIgnoredApps.count - visibleIgnored.count }

    private func appName(_ id: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return id }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    @ViewBuilder private func appIcon(_ id: String) -> some View {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable()
        } else {
            Image(systemName: "app.dashed").foregroundStyle(.tertiary)
        }
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        panel.prompt = "Ekle"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let id = Bundle(url: url)?.bundleIdentifier, !settings.clipboardIgnoredApps.contains(id) {
                settings.clipboardIgnoredApps.append(id)
            }
        }
    }

    private func confirmClear() {
        let alert = NSAlert()
        alert.messageText = "Pano geçmişi temizlensin mi?"
        alert.informativeText = "Silinen kayıtlar geri getirilemez. Şu anki pano içeriği değişmez."
        let hasPinned = !manager.history.pinned.isEmpty
        if hasPinned { alert.addButton(withTitle: "Sabitlenenler dışında temizle") }
        alert.addButton(withTitle: hasPinned ? "Tümünü sil" : "Temizle")
        alert.addButton(withTitle: "Vazgeç")
        let response = alert.runModal()
        switch (hasPinned, response) {
        case (true, .alertFirstButtonReturn): manager.clear(keepPinned: true)
        case (true, .alertSecondButtonReturn), (false, .alertFirstButtonReturn): manager.clear(keepPinned: false)
        default: return
        }
        usage = manager.store.diskUsage()
    }
}
