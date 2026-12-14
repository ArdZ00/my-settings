import SwiftUI
import ServiceManagement
import ConversionKit
import MySettingsKit

@main
struct MySettingsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var settings = AppSettings.shared
    @StateObject private var engine = ScrollEngine.shared
    @StateObject private var converter = Converter.shared

    init() {
        // Test/komut satırı:
        //   MySettings --convert <biçim> <dosya>...
        //   MySettings --tool <muteVideo|extractArchive|createPDF|mergePDF|splitPDF> <dosya>...
        let args = CommandLine.arguments
        let job: (() throws -> [URL])?
        if let i = args.firstIndex(of: "--convert"), args.count > i + 2 {
            let format = args[i + 1]
            let inputs = args[(i + 2)...].map { URL(fileURLWithPath: $0) }
            job = { try inputs.flatMap { try ConversionCatalog.convert($0, to: format) } }
        } else if let i = args.firstIndex(of: "--tool"), args.count > i + 2 {
            guard let tool = FileTool(rawValue: args[i + 1]) else {
                fputs("HATA: bilinmeyen araç \(args[i + 1])\n", stderr); exit(64)
            }
            let inputs = args[(i + 2)...].map { URL(fileURLWithPath: $0) }
            job = { try tool.run(inputs) }
        } else {
            job = nil
        }
        if let job {
            do {
                try job().forEach { print($0.path) }
                exit(0)
            } catch {
                fputs("HATA: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContent()
                .environmentObject(settings)
                .environmentObject(engine)
                .environmentObject(converter)
        } label: {
            Image(systemName: menuIcon)
        }

        Settings {
            SettingsView()
                .environmentObject(settings)
                .environmentObject(engine)
                .environmentObject(converter)
        }
    }

    private var menuIcon: String {
        if converter.working { return "arrow.triangle.2.circlepath" }
        if !engine.hasPermission { return "exclamationmark.triangle" }
        return "slider.horizontal.3"
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    static private(set) weak var shared: AppDelegate?

    private(set) var wheel: ConverterWheelController!
    private var dragMonitor: ConverterDragMonitor!

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self
        let settings = AppSettings.shared
        if !settings.didInitialLoginSetup {
            settings.didInitialLoginSetup = true
            LoginItem.setEnabled(true)
        }

        // Kaydırma
        ScrollEngine.shared.start()
        if !AXIsProcessTrusted() {
            ScrollEngine.shared.requestPermission()
        }

        // Dönüştürme ve araçlar çarkı
        let wheel = ConverterWheelController(converter: Converter.shared)
        self.wheel = wheel
        dragMonitor = ConverterDragMonitor(
            onActivate: { urls, mode, point in wheel.show(inputs: urls, mode: mode, at: point) },
            onEnd: { wheel.endDrag() }
        )

        // Pano geçmişi. Test çalıştırmalarında (ikinci kopya) gerçek pano izlenmez, kısayol alınmaz.
        let testRun = CommandLine.arguments.dropFirst().contains { $0.hasPrefix("--") }
        if !testRun { ClipboardManager.shared.start() }
        if CommandLine.arguments.contains("--clipboard-selftest") { ClipboardSelfTest.run(); return }
        if CommandLine.arguments.contains("--clipboard-keytest") { ClipboardSelfTest.keyTest(); return }
        // Test: --settings-tab <sekme> --snapshot <png>
        if let i = CommandLine.arguments.firstIndex(of: "--settings-tab"), CommandLine.arguments.count > i + 1 {
            SettingsRouter.shared.tab = CommandLine.arguments[i + 1]
            ToolWindows.open(id: "settings-test", title: "Ayarlar", size: NSSize(width: 560, height: 760)) {
                SettingsView().environmentObject(AppSettings.shared).environmentObject(ScrollEngine.shared).environmentObject(Converter.shared)
            }
            if let s = CommandLine.arguments.firstIndex(of: "--snapshot"), CommandLine.arguments.count > s + 1 {
                let path = CommandLine.arguments[s + 1]
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    let window = NSApp.windows.first { $0.isVisible && $0.frame.width > 300 }
                    if let view = window?.contentView?.superview ?? window?.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                        view.cacheDisplay(in: view.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                    }
                    exit(0)
                }
            }
            return
        }
        if CommandLine.arguments.contains("--clipboard-demo") {
            ClipboardSelfTest.demo()
            if let s = CommandLine.arguments.firstIndex(of: "--snapshot"), CommandLine.arguments.count > s + 1 {
                let path = CommandLine.arguments[s + 1]
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    let window = NSApp.windows.first { $0 is KeyPanel && $0.isVisible }
                    if let view = window?.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                        view.cacheDisplay(in: view.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                    }
                    exit(0)
                }
            }
            return
        }

        // Test: MySettings --install-tools <media|office> → bileşeni indirip kurar, sonucu yazar.
        if let i = CommandLine.arguments.firstIndex(of: "--install-tools"), CommandLine.arguments.count > i + 1,
           let component = ToolInstaller.Component(rawValue: CommandLine.arguments[i + 1]) {
            let installer = ToolInstaller.shared
            installer.install(component)
            Task { @MainActor in
                var last = ""
                while case .working(_, let message) = installer.state(component) {
                    if message != last { print("KURULUM", message); fflush(stdout); last = message }
                    try? await Task.sleep(nanoseconds: 200_000_000)
                }
                print("KURULUM sonuç:", installer.state(component), "hazır:", installer.isReady(component))
                exit(installer.isReady(component) ? 0 : 1)
            }
            return
        }

        // Test: MySettings --pdf-selftest <pdf> <klasör> | --pdf-ocrtest <pdf>
        if let i = CommandLine.arguments.firstIndex(of: "--pdf-selftest"), CommandLine.arguments.count > i + 2 {
            PDFSelfTest.run(file: URL(fileURLWithPath: CommandLine.arguments[i + 1]), out: URL(fileURLWithPath: CommandLine.arguments[i + 2]))
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--pdf-ocrtest"), CommandLine.arguments.count > i + 1 {
            PDFSelfTest.ocr(file: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
            return
        }

        // Normal açılış: ana pencere (ayara bağlı). Test çalıştırmalarında açılmaz.
        if !testRun, AppSettings.shared.showMainWindowAtLaunch { MainWindowController.shared.show() }
        if CommandLine.arguments.contains("--main-window") { MainWindowController.shared.show() }
        if CommandLine.arguments.contains("--main-window-selftest") { MainWindowController.selfTest(); return }

        // Test: MySettings --open-tool <rename|compress|resize|info|main|link|pdf|ocr|md|clean|qr|textimage|wheel> <dosya>...
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--open-tool"), args.count > i + 2 {
            let files = args[(i + 2)...].prefix { !$0.hasPrefix("--") }.map { URL(fileURLWithPath: $0) }
            switch args[i + 1] {
            case "rename": ToolLauncher.batchRename(files)
            case "compress": ToolLauncher.compressImages(files)
            case "resize": ToolLauncher.resizeImages(files)
            case "info": ToolLauncher.fileInfo(files)
            case "main":   // --open-tool main <sayfa>
                MainRouter.shared.page = MainRouter.Page(rawValue: files[0].lastPathComponent) ?? .home
                MainWindowController.shared.show()
            case "link": ToolLauncher.linkDownload()   // dosya yerine herhangi bir değer verilebilir
            case "pdf":
                // Test: --pdf-tool <araç> ile belirli araç seçili açılır.
                let tool = args.firstIndex(of: "--pdf-tool").flatMap { args.count > $0 + 1 ? PDFEditorModel.Tool(rawValue: args[$0 + 1]) : nil }
                ToolLauncher.pdfCenter(files[0], tool: tool ?? .select)
            case "ocr": ToolLauncher.textTools(.ocr, files: files)
            case "md": ToolLauncher.textTools(.markdown, files: files)
            case "clean":
                ToolLauncher.textTools(.clean)
                TextToolsModel.shared.cleanText = (try? String(contentsOf: files[0], encoding: .utf8)) ?? ""
            case "qr":
                ToolLauncher.textTools(.qr)
                TextToolsModel.shared.qrText = files[0].lastPathComponent
            case "textimage":
                ToolLauncher.textTools(.image)
                TextToolsModel.shared.imageText = files[0].deletingPathExtension().lastPathComponent
            case "wheel":
                let frame = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
                wheel.show(inputs: files, mode: .tools, at: NSPoint(x: frame.midX, y: frame.midY), keyboard: true)
            case "wheel-convert":
                let frame = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
                wheel.show(inputs: files, mode: .convert, at: NSPoint(x: frame.midX, y: frame.midY), keyboard: true)
            default: break
            }
            // Test: --snapshot <dosya.png> → 2 sn sonra açılan pencerenin görüntüsünü kaydet ve çık.
            if let s = args.firstIndex(of: "--snapshot"), args.count > s + 1 {
                let path = args[s + 1]
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                    let window = NSApp.windows.first { $0.isVisible && $0.contentView != nil && $0.frame.width > 200 }
                    if let view = window?.contentView?.superview ?? window?.contentView,
                       let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                        view.cacheDisplay(in: view.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                    }
                    exit(0)
                }
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if !CommandLine.arguments.dropFirst().contains(where: { $0.hasPrefix("--") }) { ClipboardManager.shared.saveNow() }
    }

    /// Menüden: dosya seç, ardından çarkı klavye moduyla ekranın ortasında aç.
    func chooseFiles(mode: WheelMode) {
        guard !Converter.shared.working else { return }
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Seç"
        panel.message = mode == .tools ? "Araç uygulanacak dosyaları seçin" : "Dönüştürülecek dosyaları seçin"
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        showWheel(for: panel.urls, mode: mode)
    }

    /// Çarkı ekranın ortasında, klavyeyle seçilebilir biçimde açar.
    func showWheel(for urls: [URL], mode: WheelMode) {
        guard !Converter.shared.working else { return }
        let frame = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        wheel.show(inputs: urls, mode: mode, at: NSPoint(x: frame.midX, y: frame.midY), keyboard: true)
    }

    /// Dock simgesine ya da Finder'da uygulamaya tıklanınca ana pencere açılır.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainWindowController.shared.show()
        return false
    }

    /// Pencere kapanınca uygulama kapanmaz; menü çubuğunda çalışmaya devam eder.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Finder'dan "Birlikte Aç" ile gelen dosyalar için de çark açılır.
    func application(_ application: NSApplication, open urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else { return }
        wheel.show(inputs: files, mode: .convert, at: NSEvent.mouseLocation, keyboard: true)
    }
}

/// "Oturum açılışında başlat" (macOS 13+ SMAppService).
enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    @discardableResult
    static func setEnabled(_ on: Bool) -> Error? {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            return nil
        } catch {
            return error
        }
    }
}
