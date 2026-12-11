import AppKit
import Foundation
import WebKit

/// Yerel bir HTML dosyasını sayfalara bölünmüş (A4) PDF'e çevirir; tarayıcıda "PDF olarak yazdır" gibi.
///
/// Güvenlik: JavaScript kapalıdır; http(s), ws(s) ve ftp adreslerine yapılan tüm istekler
/// içerik kurallarıyla engellenir. Yalnızca HTML dosyasının bulunduğu klasördeki dosyalar okunur.
public enum HTMLToPDF {
    public static var timeout: TimeInterval = 120

    public static func render(_ html: URL, to output: URL, cancel: CancellationFlag = CancellationFlag()) throws {
        try cancel.throwIfCancelled()
        let box = OutcomeBox()
        onMain { RenderJob.start(html: html, output: output, box: box) }
        let deadline = Date().addingTimeInterval(timeout)
        while box.outcome == nil {
            if cancel.isRaised || Date() > deadline {
                let error: ConversionError = cancel.isRaised
                    ? .cancelled : .failed("HTML sayfası zamanında işlenemedi; PDF oluşturulmadı.")
                onMain { box.finish(.failure(error)) }
                throw error
            }
            if Thread.isMainThread {
                // Ana iş parçacığından çağrıldıysa WebKit'in çalışabilmesi için çalışma döngüsü döndürülür.
                _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
            } else {
                _ = box.signal.wait(timeout: .now() + 0.05)
            }
        }
        try box.outcome?.get()
    }

    private static func onMain(_ work: @escaping @MainActor @Sendable () -> Void) {
        if Thread.isMainThread { MainActor.assumeIsolated(work) } else { DispatchQueue.main.async { MainActor.assumeIsolated(work) } }
    }

    final class OutcomeBox: @unchecked Sendable {
        let signal = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var result: Result<Void, Error>?
        var outcome: Result<Void, Error>? { lock.lock(); defer { lock.unlock() }; return result }
        /// İlk sonuç geçerlidir; sonrakiler yok sayılır.
        func finish(_ value: Result<Void, Error>) {
            lock.lock()
            if result == nil { result = value; lock.unlock(); signal.signal() } else { lock.unlock() }
        }
    }

    @MainActor private final class RenderJob: NSObject, WKNavigationDelegate {
        private static var active: Set<RenderJob> = []
        private let html: URL, output: URL, box: OutcomeBox
        private var window: NSWindow?
        private var webView: WKWebView?
        private let draft: URL

        private init(html: URL, output: URL, box: OutcomeBox) {
            self.html = html; self.output = output; self.box = box
            draft = FileManager.default.temporaryDirectory.appendingPathComponent("MySettings-print-\(UUID().uuidString).pdf")
        }

        static func start(html: URL, output: URL, box: OutcomeBox) {
            let job = RenderJob(html: html, output: output, box: box)
            active.insert(job)
            job.prepare()
        }

        private func prepare() {
            WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "MySettingsOfflineOnly",
                                                                    encodedContentRuleList: Self.blockRules) { [self] list, error in
                guard let list else {
                    end(.failure(ConversionError.failed("Güvenlik kuralları hazırlanamadı: \(error?.localizedDescription ?? "")")))
                    return
                }
                load(rules: list)
            }
        }

        /// WebKit içerik kurallarında "|" desteklenmez; her şema için ayrı kural.
        static let blockRules: String = {
            let rules = ["https?", "wss?", "ftp"].map { scheme in
                #"{"trigger":{"url-filter":"^\#(scheme)://"},"action":{"type":"block"}}"#
            }
            return "[" + rules.joined(separator: ",") + "]"
        }()

        private func load(rules: WKContentRuleList) {
            let configuration = WKWebViewConfiguration()
            configuration.defaultWebpagePreferences.allowsContentJavaScript = false
            configuration.userContentController.add(rules)
            configuration.websiteDataStore = .nonPersistent()
            // A4: 595×842 punto; görünüm genişliği sayfa genişliğine eşit.
            let frame = NSRect(x: 0, y: 0, width: 595, height: 842)
            let view = WKWebView(frame: frame, configuration: configuration)
            view.navigationDelegate = self
            let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = view
            self.window = window
            self.webView = view
            view.loadFileURL(html, allowingReadAccessTo: html.deletingLastPathComponent())
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            // Ana sayfa dışındaki gezinmeler (bağlantılar, yönlendirmeler) yalnızca yerel dosyaysa izinli.
            decisionHandler(action.request.url?.isFileURL == true || action.request.url?.scheme == "about" ? .allow : .cancel)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            // Görsellerin ve yazı tiplerinin yerleşmesi için kısa bir bekleme.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [self] in printPages() }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            end(.failure(ConversionError.failed("HTML açılamadı: \(error.localizedDescription)")))
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            end(.failure(ConversionError.failed("HTML açılamadı: \(error.localizedDescription)")))
        }

        private func printPages() {
            guard box.outcome == nil, let webView, let window else { end(.failure(ConversionError.cancelled)); return }
            let info = NSPrintInfo()
            info.paperSize = NSSize(width: 595.28, height: 841.89)
            info.topMargin = 36; info.bottomMargin = 36; info.leftMargin = 36; info.rightMargin = 36
            info.horizontalPagination = .fit
            info.verticalPagination = .automatic
            info.isHorizontallyCentered = false
            info.isVerticallyCentered = false
            info.jobDisposition = .save
            info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = draft
            let operation = webView.printOperation(with: info)
            operation.showsPrintPanel = false
            operation.showsProgressPanel = false
            operation.view?.frame = webView.bounds
            operation.runModal(for: window, delegate: self, didRun: #selector(printed(_:success:context:)), contextInfo: nil)
        }

        /// AppKit bu geri çağrıyı kendi iş parçacığında yapabilir; iş ana iş parçacığında sürdürülür.
        @objc nonisolated private func printed(_ operation: NSPrintOperation, success: Bool, context: UnsafeMutableRawPointer?) {
            DispatchQueue.main.async { MainActor.assumeIsolated { self.finishPrinting(success: success) } }
        }

        private func finishPrinting(success: Bool) {
            guard success, FileManager.default.fileExists(atPath: draft.path) else {
                end(.failure(ConversionError.failed("PDF yazdırılamadı.")))
                return
            }
            do {
                let fm = FileManager.default
                if OutputNaming.occupied(output) { try fm.removeItem(at: output) }
                try fm.moveItem(at: draft, to: output)
                end(.success(()))
            } catch {
                end(.failure(error))
            }
        }

        private func end(_ result: Result<Void, Error>) {
            box.finish(result)
            try? FileManager.default.removeItem(at: draft)
            webView?.navigationDelegate = nil
            window?.contentView = nil
            window?.close()
            webView = nil; window = nil
            Self.active.remove(self)
        }
    }
}
