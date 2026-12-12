import SwiftUI
import WebKit
import UniformTypeIdentifiers
import MySettingsKit

struct MarkdownTab: View {
    @ObservedObject var model: TextToolsModel
    @State private var preview = ""
    @State private var pending: DispatchWorkItem?
    @State private var targeted = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { model.newMarkdown() } label: { Label("Yeni", systemImage: "doc") }
                Button {
                    ToolLauncher.choose("Markdown dosyası seçin", types: MarkdownTab.types, single: true) { model.openMarkdown($0[0]) }
                } label: { Label("Aç…", systemImage: "folder") }
                Divider().frame(height: 18)
                Button { model.saveMarkdown() } label: { Label("Kaydet", systemImage: "square.and.arrow.down") }
                    .keyboardShortcut("s")
                    .disabled(!model.markdownDirty && model.markdownFile != nil)
                    .help(model.markdownFile == nil ? "Yeni .md dosyası olarak kaydeder" : "\(model.markdownFile!.lastPathComponent) dosyasına yazar (⌘S)")
                Button("Farklı kaydet…") { model.saveMarkdownAs() }
                Spacer()
                Text(model.markdownTitle + (model.markdownDirty ? " — düzenlendi" : ""))
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Menu {
                    Button("HTML olarak…") { model.exportHTML() }
                    Button("PDF olarak…") { model.exportPDF() }
                } label: { Label("Dışa aktar", systemImage: "square.and.arrow.up") }
                    .fixedSize()
                    .disabled(model.markdown.isEmpty || model.exporting)
            }
            .padding(12)

            Divider()

            HSplitView {
                TextEditor(text: $model.markdown)
                    .font(.system(size: 13, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(Color(nsColor: .textBackgroundColor))
                    .frame(minWidth: 280)
                    .overlay {
                        if model.markdown.isEmpty {
                            Text("# Başlık\n\nMarkdown yazın veya bir .md dosyasını buraya bırakın.")
                                .font(.system(size: 13, design: .monospaced)).foregroundStyle(.tertiary).allowsHitTesting(false)
                        }
                    }
                    .overlay(Rectangle().stroke(Color.accentColor, lineWidth: targeted ? 3 : 0))
                    .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
                        loadURLs(providers) { urls in
                            if let md = urls.first(where: { MarkdownTab.extensions.contains($0.pathExtension.lowercased()) }) { model.openMarkdown(md) }
                        }
                        return true
                    }
                MarkdownPreview(body: preview)
                    .frame(minWidth: 280)
            }

            Divider()
            HStack {
                if model.exporting {
                    ProgressView().controlSize(.small)
                    Text("PDF oluşturuluyor…").font(.callout).foregroundStyle(.secondary)
                    Button("İptal") { model.cancelExport() }
                }
                NoteLine(text: model.markdownNote)
                Spacer()
                Text("Önizlemede internetten görsel yüklenmez; yerel görseller .md dosyasının klasöründen okunur.")
                    .font(.caption).foregroundStyle(.tertiary).lineLimit(1)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
        }
        .onAppear { render(now: true) }
        .onChange(of: model.markdown) { _, _ in render(now: false) }
        .onChange(of: model.markdownFile) { _, _ in render(now: true) }
    }

    static let extensions: Set<String> = ["md", "markdown", "mdown", "mkd", "txt"]
    static var types: [UTType] {
        ["md", "markdown", "mdown", "mkd"].compactMap { UTType(filenameExtension: $0) } + [.plainText]
    }

    /// Yazarken her tuşta değil, kısa bir duraksamadan sonra çizilir.
    private func render(now: Bool) {
        pending?.cancel()
        let text = model.markdown, folder = model.markdownFile?.deletingLastPathComponent()
        let work = DispatchWorkItem {
            preview = MarkdownHTML.body(text) { src in
                MarkdownExport.localImage(src, in: folder).flatMap { PreviewImages.shared.dataURI($0) }
            }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (now ? 0 : 0.2), execute: work)
    }
}

/// Önizlemedeki yerel görsellerin base64 kopyaları (her tuşta yeniden okunmasın).
@MainActor final class PreviewImages {
    static let shared = PreviewImages()
    private var cache: [URL: (Date?, String)] = [:]

    func dataURI(_ url: URL) -> String? {
        let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        if let hit = cache[url], hit.0 == date { return hit.1 }
        guard let uri = MarkdownExport.dataURI(url) else { return nil }
        if cache.count > 64 { cache.removeAll() }
        cache[url] = (date, uri)
        return uri
    }
}

/// Önizleme: sayfa bir kez yüklenir, sonra yalnızca gövde değişir (kaydırma konumu korunur).
/// Uzak kaynaklar içerik kuralıyla engellenir; bağlantılar varsayılan tarayıcıda açılır.
struct MarkdownPreview: NSViewRepresentable {
    let body: String

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.setValue(false, forKey: "drawsBackground")
        context.coordinator.view = view
        // WebKit içerik kuralları "|" desteklemez: her şema ayrı kural.
        let rules = "[" + ["^https?://", "^ftp://", "^wss?://"].map {
            #"{"trigger":{"url-filter":"\#($0)"},"action":{"type":"block"}}"#
        }.joined(separator: ",") + "]"
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "MySettingsMarkdownOffline", encodedContentRuleList: rules) { list, _ in
            MainActor.assumeIsolated {
                if let list { view.configuration.userContentController.add(list) }
                // Kural derlenemezse önizleme yüklenmez (gizlilik önce).
                guard list != nil else { return }
                view.loadHTMLString(MarkdownHTML.document("", title: "Önizleme"), baseURL: nil)
            }
        }
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.show(body)
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        weak var view: WKWebView?
        private var loaded = false
        private var latest = ""

        func show(_ html: String) {
            latest = html
            guard loaded, let view else { return }
            let json = (try? JSONSerialization.data(withJSONObject: [html])).flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
            view.evaluateJavaScript("document.querySelector('article').innerHTML = \(json)[0];", completionHandler: nil)
            // Test: --md-preview-snapshot <png> → önizlemenin kendi görüntüsü (cacheDisplay WebKit'i çizmez).
            let args = CommandLine.arguments
            if !html.isEmpty, let i = args.firstIndex(of: "--md-preview-snapshot"), args.count > i + 1 {
                let path = args[i + 1]
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    view.takeSnapshot(with: nil) { image, _ in
                        guard let tiff = image?.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return }
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                    }
                }
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            loaded = true
            show(latest)
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            if action.navigationType == .linkActivated, let url = action.request.url {
                if url.fragment != nil, url.scheme == "about" || url.scheme == nil {
                    decisionHandler(.allow); return
                }
                if ["http", "https", "mailto"].contains(url.scheme ?? "") { NSWorkspace.shared.open(url) }
                decisionHandler(.cancel)
                return
            }
            decisionHandler(action.navigationType == .other ? .allow : .cancel)
        }
    }
}
