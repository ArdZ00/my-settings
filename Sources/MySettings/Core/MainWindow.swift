import AppKit
import SwiftUI
import MySettingsKit

/// Dock'ta görünen ana pencere. Pencere açıkken uygulama Dock'ta ve ⌘⇥ listesinde
/// görünür; kapatılınca ya da küçültülünce pencere gizlenir, Dock simgesi kalkar ve
/// uygulama menü çubuğunda çalışmaya devam eder.
@MainActor final class MainWindowController: NSObject, NSWindowDelegate {
    static let shared = MainWindowController()
    private var window: NSWindow?

    var isVisible: Bool { window?.isVisible == true }

    func show() {
        let window = self.window ?? makeWindow()
        self.window = window
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// Pencereyi gizler ve menü çubuğuna çekilir.
    func hideToMenuBar() {
        window?.orderOut(nil)
        NSApp.setActivationPolicy(.accessory)
    }

    private func makeWindow() -> NSWindow {
        let window = MenuBarHidingWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 660),
                                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                         backing: .buffered, defer: false)
        window.title = "My Settings"
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 820, height: 540)
        window.setFrameAutosaveName("MySettingsMainWindow")
        if !window.setFrameUsingName("MySettingsMainWindow") { window.center() }
        window.delegate = self
        window.contentView = NSHostingView(rootView: MainView()
            .environmentObject(AppSettings.shared)
            .environmentObject(ScrollEngine.shared)
            .environmentObject(Converter.shared))
        return window
    }

    /// Test: --main-window-selftest → aç / kapat / küçült / yeniden aç davranışını denetler.
    static func selfTest() {
        let c = shared
        var failures = 0
        func check(_ name: String, _ ok: Bool) {
            print(ok ? "OK  " : "FAIL", name); if !ok { failures += 1 }
        }
        func dock() -> Bool { NSApp.activationPolicy() == .regular }
        c.show()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            check("açılınca pencere görünür", c.isVisible)
            check("açılınca Dock'ta", dock())
            c.window?.performClose(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                check("kapatınca pencere gizli", !c.isVisible)
                check("kapatınca Dock'tan kalktı", !dock())
                check("kapatınca pencere silinmedi", c.window != nil)
                _ = (NSApp.delegate as? NSApplicationDelegate)?.applicationShouldHandleReopen?(NSApp, hasVisibleWindows: false)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    check("Dock/Finder'dan yeniden açılınca görünür", c.isVisible && dock())
                    c.window?.performMiniaturize(nil)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        check("küçültünce pencere gizli", !c.isVisible)
                        check("küçültünce Dock'a küçülmedi", c.window?.isMiniaturized == false)
                        check("küçültünce Dock'tan kalktı", !dock())
                        MainRouter.shared.page = .link
                        c.show()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                            check("yeniden açılınca görünür", c.isVisible && dock())
                            print("SONUÇ", failures == 0 ? "başarılı" : "\(failures) hata")
                            exit(failures == 0 ? 0 : 1)
                        }
                    }
                }
            }
        }
    }

    // Kırmızı düğme: uygulamayı kapatmaz, menü çubuğuna çeker.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        hideToMenuBar()
        return false
    }
}

/// Sarı (küçült) düğmesi pencereyi Dock'a küçültmek yerine menü çubuğuna çeker.
private final class MenuBarHidingWindow: NSWindow {
    override func miniaturize(_ sender: Any?) {
        MainActor.assumeIsolated { MainWindowController.shared.hideToMenuBar() }
    }
    override func performMiniaturize(_ sender: Any?) {
        MainActor.assumeIsolated { MainWindowController.shared.hideToMenuBar() }
    }
}

// MARK: - Görünüm

@MainActor final class MainRouter: ObservableObject {
    static let shared = MainRouter()
    enum Page: String, CaseIterable, Identifiable {
        case home, convert, link, pdf, text, files, clipboard, settings
        var id: String { rawValue }
        var title: String {
            switch self {
            case .home: return "Genel bakış"
            case .convert: return "Dönüştür"
            case .link: return "Bağlantıdan indir"
            case .pdf: return "PDF Merkezi"
            case .text: return "Metin araçları"
            case .files: return "Dosya araçları"
            case .clipboard: return "Pano geçmişi"
            case .settings: return "Ayarlar"
            }
        }
        var symbol: String {
            switch self {
            case .home: return "square.grid.2x2"
            case .convert: return "arrow.triangle.2.circlepath"
            case .link: return "arrow.down.circle"
            case .pdf: return "doc.richtext"
            case .text: return "text.viewfinder"
            case .files: return "folder"
            case .clipboard: return "list.clipboard"
            case .settings: return "gearshape"
            }
        }
    }
    @Published var page: Page? = .home
}

struct MainView: View {
    @ObservedObject private var router = MainRouter.shared

    var body: some View {
        NavigationSplitView {
            List(MainRouter.Page.allCases, selection: $router.page) { page in
                Label(page.title, systemImage: page.symbol).tag(page)
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210)
        } detail: {
            switch router.page ?? .home {
            case .home: HomePage()
            case .convert: ConvertPage()
            case .link: LinkDownloadView()
            case .pdf: PDFPage()
            case .text: TextPage()
            case .files: FilesPage()
            case .clipboard: ClipboardPage()
            case .settings: EmbeddedSettingsView()
            }
        }
    }
}

/// Başlık, açıklama ve bir dizi eylem kartından oluşan sayfa.
private struct ActionPage<Extra: View>: View {
    let title: String
    let subtitle: String
    let actions: [PageAction]
    @ViewBuilder var extra: Extra

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.largeTitle.bold())
                    Text(subtitle).foregroundStyle(.secondary)
                }
                extra
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 12)], spacing: 12) {
                    ForEach(actions) { ActionCard(action: $0) }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

extension ActionPage where Extra == EmptyView {
    init(title: String, subtitle: String, actions: [PageAction]) {
        self.init(title: title, subtitle: subtitle, actions: actions) { EmptyView() }
    }
}

struct PageAction: Identifiable {
    let id = UUID()
    let title: String
    let detail: String
    let symbol: String
    var enabled = true
    let run: @MainActor () -> Void
}

private struct ActionCard: View {
    let action: PageAction
    var body: some View {
        Button(action: action.run) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: action.symbol)
                    .font(.title2).foregroundStyle(.tint)
                    .frame(width: 30)
                VStack(alignment: .leading, spacing: 3) {
                    Text(action.title).font(.headline)
                    Text(action.detail).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .disabled(!action.enabled)
        .opacity(action.enabled ? 1 : 0.5)
    }
}

/// Dosya bırakma alanı: bırakılan dosyalar için dönüştürme ya da araç çarkı açılır.
private struct DropZone: View {
    let mode: WheelMode
    @State private var targeted = false

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "tray.and.arrow.down").font(.system(size: 30)).foregroundStyle(.secondary)
            Text(mode == .convert ? "Dönüştürülecek dosyaları buraya bırakın" : "Araç uygulanacak dosyaları buraya bırakın")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 130)
        .background(RoundedRectangle(cornerRadius: 14)
            .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [7]))
            .foregroundStyle(targeted ? Color.accentColor : Color.secondary.opacity(0.4)))
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            let group = DispatchGroup()
            var urls: [URL] = []
            let lock = NSLock()
            for provider in providers {
                group.enter()
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    if let url { lock.lock(); urls.append(url); lock.unlock() }
                    group.leave()
                }
            }
            group.notify(queue: .main) { if !urls.isEmpty { AppDelegate.shared?.showWheel(for: urls, mode: mode) } }
            return true
        }
    }
}

private struct HomePage: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var engine: ScrollEngine
    @EnvironmentObject private var converter: Converter

    var body: some View {
        ActionPage(title: "My Settings", subtitle: "Pencereyi kapatınca ya da küçültünce uygulama menü çubuğunda çalışmaya devam eder.",
                   actions: [
                    PageAction(title: "Dosya dönüştür", detail: "Görsel, ses, video, belge, arşiv", symbol: "arrow.triangle.2.circlepath",
                               enabled: !converter.working) { AppDelegate.shared?.chooseFiles(mode: .convert) },
                    PageAction(title: "Bağlantıdan indir", detail: "YouTube → MP3 / MP4", symbol: "arrow.down.circle") {
                        MainRouter.shared.page = .link
                    },
                    PageAction(title: "PDF Merkezi", detail: "Düzenle, karart, OCR, birleştir", symbol: "doc.richtext") { PDFPage.open() },
                    PageAction(title: "Ekrandan metin kopyala", detail: "Ekranda seçtiğiniz alandaki metni tanır", symbol: "text.viewfinder") {
                        ToolLauncher.textTools(.ocr)
                        TextToolsModel.shared.extractFromScreen()
                    },
                    PageAction(title: "Pano geçmişi", detail: settings.clipboardHotKey.title, symbol: "list.clipboard",
                               enabled: settings.clipboardEnabled) { ClipboardPanelController.shared.show() },
                    PageAction(title: "Ayarlar", detail: "Kaydırma, çarklar, bileşenler", symbol: "gearshape") {
                        MainRouter.shared.page = .settings
                    },
                   ]) {
            if converter.working {
                HStack {
                    ProgressView(value: converter.progress ?? 0).frame(maxWidth: 240)
                    Text("Çalışıyor: \(converter.status)").foregroundStyle(.secondary)
                    Button("İptal") { converter.cancel() }
                }
            }
            if !engine.hasPermission {
                HStack {
                    Label("Kaydırma ve çarklar için Erişilebilirlik izni gerekli.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Button("İzin ver…") { engine.requestPermission() }
                }
            }
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Fare kaydırmasını ters çevir", isOn: $settings.enabled)
                    Toggle("Dönüştürme çarkı (\(settings.converterModifier.title) + sürükle)", isOn: $settings.converterEnabled)
                    Toggle("Araçlar çarkı (\(settings.toolsModifier.title) + sürükle)", isOn: $settings.toolsEnabled)
                    Toggle("Pano geçmişini kaydet", isOn: $settings.clipboardEnabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            }
        }
    }
}

private struct ConvertPage: View {
    @EnvironmentObject private var converter: Converter
    var body: some View {
        ActionPage(title: "Dönüştür", subtitle: "Dosyaları bırakın ya da seçin; uygun biçimler çarkta gösterilir. Asıl dosyalar değiştirilmez.",
                   actions: [
                    PageAction(title: "Dosya seç ve dönüştür…", detail: "Biçim çarkını açar", symbol: "arrow.triangle.2.circlepath",
                               enabled: !converter.working) { AppDelegate.shared?.chooseFiles(mode: .convert) },
                    PageAction(title: "Dosya seç ve araç uygula…", detail: "Sesi kaldır, arşiv aç, PDF birleştir/böl …", symbol: "wrench.and.screwdriver",
                               enabled: !converter.working) { AppDelegate.shared?.chooseFiles(mode: .tools) },
                   ]) {
            DropZone(mode: .convert)
            if converter.working {
                HStack {
                    ProgressView(value: converter.progress ?? 0).frame(maxWidth: 240)
                    Text(converter.status).foregroundStyle(.secondary)
                    Button("İptal") { converter.cancel() }
                }
            }
        }
    }
}

private struct PDFPage: View {
    static func open() {
        ToolLauncher.choose("Düzenlenecek PDF'i seçin", pdf: true, single: true) { ToolLauncher.pdfCenter($0[0]) }
    }
    var body: some View {
        ActionPage(title: "PDF Merkezi", subtitle: "PDF'ler bir kopya üzerinde düzenlenir; kaynak dosya hiçbir zaman değiştirilmez.",
                   actions: [
                    PageAction(title: "PDF aç…", detail: "Metin düzenle, karart, açıklama, OCR", symbol: "doc.richtext") { Self.open() },
                    PageAction(title: "PDF birleştir…", detail: "Seçilen PDF'leri tek dosyada birleştirir", symbol: "doc.on.doc") {
                        ToolLauncher.choose("Birleştirilecek PDF'leri seçin", pdf: true) { Converter.shared.runTool($0, tool: .mergePDF) }
                    },
                    PageAction(title: "PDF böl…", detail: "Her sayfayı ayrı PDF yapar", symbol: "scissors") {
                        ToolLauncher.choose("Bölünecek PDF'i seçin", pdf: true) { Converter.shared.runTool($0, tool: .splitPDF) }
                    },
                    PageAction(title: "Görsellerden PDF…", detail: "Seçilen görselleri tek PDF yapar", symbol: "photo.on.rectangle") {
                        ToolLauncher.choose("PDF yapılacak görselleri seçin", images: true) { Converter.shared.runTool($0, tool: .createPDF) }
                    },
                   ])
    }
}

private struct TextPage: View {
    var body: some View {
        ActionPage(title: "Metin araçları", subtitle: "Metin tanıma tamamen bu Mac'te çalışır.",
                   actions: [
                    PageAction(title: "Ekrandan metin kopyala", detail: "Ekranda bir alan seçin", symbol: "viewfinder") {
                        ToolLauncher.textTools(.ocr)
                        TextToolsModel.shared.extractFromScreen()
                    },
                    PageAction(title: "Dosyadan metin çıkar…", detail: "Görsel ya da PDF", symbol: "doc.text.magnifyingglass") {
                        ToolLauncher.choose("Metni çıkarılacak görselleri veya PDF'leri seçin", types: [.image, .pdf]) { ToolLauncher.textTools(.ocr, files: $0) }
                    },
                    PageAction(title: "Metin temizle", detail: "Boşluk, satır, büyük/küçük harf", symbol: "eraser") { ToolLauncher.textTools(.clean) },
                    PageAction(title: "Markdown düzenleyici", detail: "Önizleme, PDF/HTML dışa aktarma", symbol: "text.document") { ToolLauncher.textTools(.markdown) },
                    PageAction(title: "QR kod oluştur", detail: "Metin ya da bağlantıdan", symbol: "qrcode") { ToolLauncher.textTools(.qr) },
                    PageAction(title: "Metinden görsel", detail: "Metni PNG olarak kaydet", symbol: "photo") { ToolLauncher.textTools(.image) },
                   ])
    }
}

private struct FilesPage: View {
    var body: some View {
        ActionPage(title: "Dosya araçları", subtitle: "Sonuçlar yeni dosya olarak kaydedilir; asıl dosyalar korunur.",
                   actions: [
                    PageAction(title: "Toplu yeniden adlandır…", detail: "Önizlemeyle", symbol: "character.cursor.ibeam") {
                        ToolLauncher.choose("Yeniden adlandırılacak dosyaları seçin") { ToolLauncher.batchRename($0) }
                    },
                    PageAction(title: "Görsel sıkıştır…", detail: "Boyutu küçült", symbol: "arrow.down.right.and.arrow.up.left") {
                        ToolLauncher.choose("Sıkıştırılacak görselleri seçin", images: true) { ToolLauncher.compressImages($0) }
                    },
                    PageAction(title: "Görsel boyutlandır…", detail: "Genişlik/yükseklik", symbol: "aspectratio") {
                        ToolLauncher.choose("Boyutlandırılacak görselleri seçin", images: true) { ToolLauncher.resizeImages($0) }
                    },
                    PageAction(title: "Dosya bilgisi…", detail: "Ayrıntılar ve meta veriler", symbol: "info.circle") {
                        ToolLauncher.choose("Bilgisi gösterilecek dosyayı seçin") { ToolLauncher.fileInfo($0) }
                    },
                   ]) {
            DropZone(mode: .tools)
        }
    }
}

private struct ClipboardPage: View {
    @EnvironmentObject private var settings: AppSettings
    var body: some View {
        ActionPage(title: "Pano geçmişi", subtitle: "Kopyaladıklarınız yalnızca bu Mac'te saklanır. Kısayol: \(settings.clipboardHotKey.title)",
                   actions: [
                    PageAction(title: "Pano geçmişini aç", detail: settings.clipboardHotKey.title, symbol: "list.clipboard",
                               enabled: settings.clipboardEnabled) { ClipboardPanelController.shared.show() },
                    PageAction(title: "Pano ayarları", detail: "Sınır, görseller, hariç uygulamalar", symbol: "gearshape") {
                        SettingsRouter.shared.tab = "clipboard"
                        MainRouter.shared.page = .settings
                    },
                   ]) {
            Toggle("Pano geçmişini kaydet", isOn: $settings.clipboardEnabled)
        }
    }
}
