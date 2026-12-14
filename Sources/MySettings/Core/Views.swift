import SwiftUI
import MySettingsKit

// MARK: - Menü çubuğu menüsü

struct MenuContent: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var engine: ScrollEngine
    @EnvironmentObject private var converter: Converter
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        if converter.working {
            Text("Çalışıyor: \(converter.status)\(progressText)")
            Button("İşlemi iptal et") { converter.cancel() }
            Divider()
        }
        if !engine.hasPermission {
            Button("⚠️ Erişilebilirlik izni gerekli…") { engine.requestPermission() }
            Divider()
        }

        Button("My Settings penceresini aç") { MainWindowController.shared.show() }
        Divider()

        Toggle("Fare kaydırmasını ters çevir", isOn: $settings.enabled)
        Toggle("Dönüştürme çarkı (\(settings.converterModifier.title) + sürükle)", isOn: $settings.converterEnabled)
        Toggle("Araçlar çarkı (\(settings.toolsModifier.title) + sürükle)", isOn: $settings.toolsEnabled)
        Toggle("Pano geçmişini kaydet", isOn: $settings.clipboardEnabled)

        Divider()

        Button("Dosya seç ve dönüştür…") { AppDelegate.shared?.chooseFiles(mode: .convert) }
            .disabled(converter.working)
        Button("Dosya seç ve araç uygula…") { AppDelegate.shared?.chooseFiles(mode: .tools) }
            .disabled(converter.working)
        Button("Bağlantıdan indir (YouTube → MP3/MP4)…") { ToolLauncher.linkDownload() }
        Button("Pano geçmişi (\(settings.clipboardHotKey.title))") { ClipboardPanelController.shared.show() }
            .disabled(!settings.clipboardEnabled)
        Button("PDF Merkezi…") {
            ToolLauncher.choose("Düzenlenecek PDF'i seçin", pdf: true, single: true) { ToolLauncher.pdfCenter($0[0]) }
        }
        Menu("Metin araçları") {
            Button("Ekrandan metin kopyala") {
                ToolLauncher.textTools(.ocr)
                TextToolsModel.shared.extractFromScreen()
            }
            Button("Dosyadan metin çıkar…") {
                ToolLauncher.choose("Metni çıkarılacak görselleri veya PDF'leri seçin", types: [.image, .pdf]) { ToolLauncher.textTools(.ocr, files: $0) }
            }
            Divider()
            Button("Metin temizle") { ToolLauncher.textTools(.clean) }
            Button("Markdown düzenleyici") { ToolLauncher.textTools(.markdown) }
            Button("QR kod oluştur") { ToolLauncher.textTools(.qr) }
            Button("Metinden görsel") { ToolLauncher.textTools(.image) }
        }
        Menu("Dosya araçları") {
            Button("Toplu yeniden adlandır…") {
                ToolLauncher.choose("Yeniden adlandırılacak dosyaları seçin") { ToolLauncher.batchRename($0) }
            }
            Button("Görsel sıkıştır…") {
                ToolLauncher.choose("Sıkıştırılacak görselleri seçin", images: true) { ToolLauncher.compressImages($0) }
            }
            Button("Görsel boyutlandır…") {
                ToolLauncher.choose("Boyutlandırılacak görselleri seçin", images: true) { ToolLauncher.resizeImages($0) }
            }
            Button("Dosya bilgisi…") {
                ToolLauncher.choose("Bilgisi gösterilecek dosyayı seçin") { ToolLauncher.fileInfo($0) }
            }
        }

        Divider()

        Button("Ayarlar…") {
            NSApp.activate(ignoringOtherApps: true)
            openSettings()
        }
        .keyboardShortcut(",")

        Button("My Settings'ten çık") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private var progressText: String {
        converter.progress.map { " (%\(Int($0 * 100)))" } ?? ""
    }
}

// MARK: - Ayarlar penceresi

/// Ayarlar penceresini belirli sekmede açmak için.
@MainActor final class SettingsRouter: ObservableObject {
    static let shared = SettingsRouter()
    @Published var tab = "scroll"
}

struct SettingsView: View {
    @ObservedObject private var router = SettingsRouter.shared

    var body: some View {
        TabView(selection: $router.tab) {
            ScrollSettingsTab()
                .tabItem { Label("Kaydırma", systemImage: "computermouse") }.tag("scroll")
            ConvertSettingsTab()
                .tabItem { Label("Dönüştürme", systemImage: "arrow.triangle.2.circlepath") }.tag("convert")
            ToolsSettingsTab()
                .tabItem { Label("Araçlar", systemImage: "wrench.and.screwdriver") }.tag("tools")
            PDFSettingsTab()
                .tabItem { Label("PDF Merkezi", systemImage: "doc.richtext") }.tag("pdf")
            TextSettingsTab()
                .tabItem { Label("Metin", systemImage: "text.viewfinder") }.tag("text")
            ClipboardSettingsTab()
                .tabItem { Label("Pano", systemImage: "list.clipboard") }.tag("clipboard")
            GeneralSettingsTab()
                .tabItem { Label("Genel", systemImage: "gearshape") }.tag("general")
        }
        .frame(width: 560)
    }
}

/// Ana penceredeki Ayarlar sayfası: aynı sekmeler, pencere içinde düz seçiciyle.
struct EmbeddedSettingsView: View {
    @ObservedObject private var router = SettingsRouter.shared
    private let tabs: [(String, String, String)] = [
        ("scroll", "Kaydırma", "computermouse"), ("convert", "Dönüştürme", "arrow.triangle.2.circlepath"),
        ("tools", "Araçlar", "wrench.and.screwdriver"), ("pdf", "PDF", "doc.richtext"),
        ("text", "Metin", "text.viewfinder"), ("clipboard", "Pano", "list.clipboard"), ("general", "Genel", "gearshape"),
    ]

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $router.tab) {
                ForEach(tabs, id: \.0) { Text($0.1).tag($0.0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding([.horizontal, .top], 20)
            ScrollView {
                Group {
                    switch router.tab {
                    case "convert": ConvertSettingsTab()
                    case "tools": ToolsSettingsTab()
                    case "pdf": PDFSettingsTab()
                    case "text": TextSettingsTab()
                    case "clipboard": ClipboardSettingsTab()
                    case "general": GeneralSettingsTab()
                    default: ScrollSettingsTab()
                    }
                }
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
        }
    }
}

private struct ScrollSettingsTab: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var engine: ScrollEngine

    var body: some View {
        Form {
            Section("Durum") {
                LabeledContent("Erişilebilirlik izni") {
                    if engine.hasPermission {
                        Label("Verildi", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else {
                        Button("İzin ver…") { engine.requestPermission() }
                    }
                }
                LabeledContent("Çalışıyor") {
                    Text(engine.isRunning ? "Evet" : "Hayır")
                        .foregroundStyle(engine.isRunning ? .primary : .secondary)
                }
                LabeledContent("Son kaydırma kaynağı") {
                    Text(engine.lastSource.rawValue)
                }
            }

            Section {
                Toggle("Fare kaydırmasını ters çevir", isOn: $settings.enabled)
                Toggle("Dikey (normal teker)", isOn: $settings.reverseVertical)
                    .disabled(!settings.enabled)
                Toggle("Yatay (Shift + teker, yan teker)", isOn: $settings.reverseHorizontal)
                    .disabled(!settings.enabled)
            } header: {
                Text("Fare")
            } footer: {
                Text("Trackpad'e dokunulmaz; sistemdeki \"Doğal kaydırma\" açık kalmalı. Magic Mouse ve bazı yumuşak kaydırma sürücüleri trackpad gibi göründüğü için çevrilmez.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct ConvertSettingsTab: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var converter: Converter

    var body: some View {
        Form {
            Section {
                Toggle("Dönüştürme çarkını kullan", isOn: $settings.converterEnabled)
                Picker("Açan tuş", selection: $settings.converterModifier) {
                    ForEach(WheelModifier.allCases) { Text($0.title).tag($0) }
                }
                .disabled(!settings.converterEnabled)
            } header: {
                Text("Dönüştürme çarkı")
            } footer: {
                Text("Finder'da bir dosyayı sürüklerken \(settings.converterModifier.title) tuşuna basın; açılan çarkta dosyayı bir biçimin üzerine bırakın.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Görsel, PDF, metin, arşiv") {
                    Label("Hazır", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }
                ForEach(ToolInstaller.Component.allCases) { ComponentRow(component: $0) }
            } header: {
                Text("Bileşenler")
            } footer: {
                Text("Ses/video ve Office dönüşümleri ek bileşen gerektirir. İndirme yalnızca \"İndir\"e bastığınızda yapılır; sabit sürümler resmî kaynaklardan alınır, doğrulanır ve ~/Library/Application Support/My Settings/Tools içine kurulur.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }

}

private struct ToolsSettingsTab: View {
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        Form {
            Section {
                Toggle("Araçlar çarkını kullan", isOn: $settings.toolsEnabled)
                Picker("Açan tuş", selection: $settings.toolsModifier) {
                    ForEach(WheelModifier.allCases) { Text($0.title).tag($0) }
                }
                .disabled(!settings.toolsEnabled)
            } header: {
                Text("Araçlar çarkı")
            } footer: {
                Text("Sürüklerken \(settings.toolsModifier.title) tuşuna basın. Çark yalnızca seçili dosyalara uyan araçları gösterir; sürüklerken tuşu değiştirerek iki çark arasında geçebilirsiniz.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("Dosya türüne göre araçlar") {
                toolLine("photo", "Görsel", "Metni çıkar, Sıkıştır, Boyutlandır, (çoklu) PDF oluştur")
                toolLine("film", "Video", "Sesi kaldır")
                toolLine("doc.richtext", "PDF", "PDF Merkezi, Metni çıkar, Sayfalara böl, (çoklu) Birleştir")
                toolLine("text.document", "Markdown", "Önizle ve dışa aktar (HTML/PDF)")
                toolLine("archivebox", "Arşiv", "Arşivi aç")
                toolLine("doc.on.doc", "Tüm dosyalar", "Yeniden adlandır, (tek dosya) Bilgi")
            }

            Section {
                Toggle("Bitince sonucu Finder'da göster", isOn: $settings.revealOutputs)
                Toggle("Çarkta ses ve titreşim", isOn: $settings.wheelFeedback)
            } header: {
                Text("Ortak")
            } footer: {
                Text("Tüm araçlar yeni dosya oluşturur, orijinal korunur. Tek istisna yeniden adlandırmadır: önizleme ve onaydan sonra yerinde yapılır, \"Geri al\" ile döndürülebilir.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func toolLine(_ symbol: String, _ title: String, _ tools: String) -> some View {
        LabeledContent {
            Text(tools).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
        } label: {
            Label(title, systemImage: symbol)
        }
    }
}

private struct GeneralSettingsTab: View {
    @EnvironmentObject private var settings: AppSettings
    @State private var launchAtLogin = LoginItem.isEnabled
    @State private var loginError: String?

    var body: some View {
        Form {
            Section {
                Toggle("Oturum açılışında başlat", isOn: Binding(
                    get: { launchAtLogin },
                    set: { newValue in
                        loginError = LoginItem.setEnabled(newValue)?.localizedDescription
                        launchAtLogin = LoginItem.isEnabled
                    }
                ))
                if let loginError {
                    Text(loginError).font(.footnote).foregroundStyle(.red)
                }
                Toggle("Açılışta ana pencereyi göster", isOn: $settings.showMainWindowAtLaunch)
            } footer: {
                Text("Ana pencere açıkken uygulama Dock'ta görünür. Pencereyi kapatınca ya da küçültünce Dock'tan kalkar ve menü çubuğunda çalışmaya devam eder. Kapalıyken uygulama oturum açılışında yalnızca menü çubuğunda başlar.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { launchAtLogin = LoginItem.isEnabled }
    }
}

private struct PDFSettingsTab: View {
    @EnvironmentObject private var settings: AppSettings
    private let languages: [(String, String)] = [("tr-TR", "Türkçe"), ("en-US", "İngilizce"), ("de-DE", "Almanca"),
                                                 ("fr-FR", "Fransızca"), ("es-ES", "İspanyolca"), ("it-IT", "İtalyanca")]

    var body: some View {
        Form {
            Section {
                Button("PDF aç…") {
                    ToolLauncher.choose("Düzenlenecek PDF'i seçin", pdf: true, single: true) { ToolLauncher.pdfCenter($0[0]) }
                }
            } header: {
                Text("PDF Merkezi")
            } footer: {
                Text("Araçlar çarkında tek bir PDF sürüklerken \"PDF Merkezi\" yaprağıyla da açılır. Düzenlemeler bellekteki kopyada yapılır, her adım geri alınabilir; kaydederken yeni dosya oluşturulur, orijinal değişmez.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                ForEach(languages, id: \.0) { code, name in
                    Toggle(name, isOn: Binding(
                        get: { settings.ocrLanguages.contains(code) },
                        set: { on in
                            if on { settings.ocrLanguages.append(code) } else if settings.ocrLanguages.count > 1 { settings.ocrLanguages.removeAll { $0 == code } }
                        }))
                    .disabled(!TextRecognizer.supportedLanguages.contains(code))
                }
            } header: {
                Text("Metin tanıma (OCR) dilleri")
            } footer: {
                Text("PDF Merkezi'ndeki OCR ve Metin Araçları'ndaki \"Metin çıkar\" bu dilleri kullanır. Apple Vision ile tamamen bu Mac'te çalışır; hiçbir veri dışarı gönderilmez.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("İçerik ve katman") {
                LabeledContent("Gerçek içerik", value: "Metni düzenle, Metin ekle, Karart, Görsel/İmza")
                LabeledContent("Açıklama katmanı", value: "Vurgu, Not, Metin kutusu, Şekil, Kalem")
                Text("PDF içerik motoru: PDFium (BSD-3/Apache-2.0). Karartma, alttaki metni ve görüntüyü gerçekten siler ve sonucu doğrular.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct ComponentRow: View {
    let component: ToolInstaller.Component
    @ObservedObject private var installer = ToolInstaller.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(component.title)
                    Text(component.detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                trailing
            }
            switch installer.state(component) {
            case .working(let progress, let message):
                HStack {
                    if let progress { ProgressView(value: progress) } else { ProgressView().controlSize(.small) }
                    Button("İptal") { installer.cancel(component) }
                }
                Text(message).font(.caption).foregroundStyle(.secondary)
            case .failed(let message):
                Text("Kurulamadı: \(message)").font(.caption).foregroundStyle(.red)
            case .idle:
                EmptyView()
            }
        }
    }

    @ViewBuilder private var trailing: some View {
        if case .working = installer.state(component) {
            EmptyView()
        } else if installer.isReady(component) {
            HStack(spacing: 8) {
                Label("Hazır", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                if installer.isInstalledHere(component) {
                    Menu { Button("Kaldır…") { installer.remove(component) } } label: { Image(systemName: "ellipsis.circle") }
                        .menuStyle(.borderlessButton).fixedSize()
                }
            }
        } else {
            Button("İndir") { installer.install(component) }
        }
    }
}

private struct TextSettingsTab: View {
    var body: some View {
        Form {
            Section {
                ForEach(TextToolsModel.Tab.allCases) { tab in
                    LabeledContent {
                        Button("Aç") { ToolLauncher.textTools(tab) }
                    } label: {
                        Label(tab.title, systemImage: tab.symbol)
                    }
                }
            } header: {
                Text("Metin Araçları")
            } footer: {
                Text("Menü çubuğundaki \"Metin araçları\" menüsünden de açılır. Araçlar çarkında görsel veya PDF sürüklerken \"Metni çıkar\", Markdown dosyasında \"Önizle\" yaprağı çıkar.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Ekran Kaydı izni") {
                    if CGPreflightScreenCaptureAccess() {
                        Label("Verildi", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Button("İzin ver…") {
                            CGRequestScreenCaptureAccess()
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                }
            } header: {
                Text("Ekrandan metin")
            } footer: {
                Text("\"Ekrandan metin kopyala\" yalnızca seçtiğiniz bölgenin görüntüsünü alır, metni tanıyıp panoya kopyalar; görüntü saklanmaz. Tanıma dilleri PDF Merkezi sekmesindeki OCR ayarından gelir.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}
