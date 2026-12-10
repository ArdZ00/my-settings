import SwiftUI
import PDFKit
import NashiCore
import MySettingsKit

/// PDF Merkezi: solda sayfalar, ortada belge, sağda seçili aracın ayarları.
struct PDFEditorView: View {
    @ObservedObject var model: PDFEditorModel

    var body: some View {
        VStack(spacing: 0) {
            PDFToolbar(model: model)
            Divider()
            HSplitView {
                PageSidebar(model: model)
                    .frame(minWidth: 150, idealWidth: 170, maxWidth: 240)
                ZStack(alignment: .bottom) {
                    PDFCanvas(model: model)
                    if let banner = model.banner {
                        BannerView(banner: banner) { model.banner = nil }
                            .padding(10)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .frame(minWidth: 420)
                PDFInspector(model: model)
                    .frame(minWidth: 260, idealWidth: 290, maxWidth: 360)
            }
        }
        .overlay { if let busy = model.busy { BusyOverlay(busy: busy) } }
        .animation(.easeOut(duration: 0.15), value: model.banner?.id)
        .sheet(isPresented: $model.showSaveSheet) { SaveSheet(model: model) }
        .sheet(isPresented: $model.showCompressSheet) { CompressSheet(model: model) }
        .sheet(isPresented: $model.showSignaturePad) { SignaturePad(model: model) }
    }
}

// MARK: - Araç çubuğu

private struct PDFToolbar: View {
    @ObservedObject var model: PDFEditorModel

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 2) {
                Button { model.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                    .help(model.copy.undoLabel.map { "Geri al: \($0) (⌘Z)" } ?? "Geri al (⌘Z)")
                    .keyboardShortcut("z", modifiers: .command)
                    .disabled(!model.copy.canUndo || model.busy != nil)
                Button { model.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                    .help(model.copy.redoLabel.map { "Yinele: \($0) (⇧⌘Z)" } ?? "Yinele (⇧⌘Z)")
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .disabled(!model.copy.canRedo || model.busy != nil)
            }
            Divider().frame(height: 30)
            toolGroup("İÇERİK", color: .green, [.select, .editText, .addText, .redact, .image])
            Divider().frame(height: 30)
            toolGroup("KATMAN", color: .orange, [.highlight, .underline, .strike, .note, .textBox, .rectangle, .ellipse, .arrow, .line, .ink])
            Spacer(minLength: 8)
            Menu {
                Section("Metin") {
                    Button("Metin tanı (OCR)…") { model.runOCR() }
                    Button("Tüm metni kopyala") { model.copyAllText() }
                }
                Section("Dosya") {
                    Button("Sıkıştır…") { model.showCompressSheet = true }
                    Button("Açıklamaları sayfaya göm (düzleştir)") { model.flatten() }
                    Button("Yazdır…") { model.printDocument() }.keyboardShortcut("p")
                }
                Section("Dışa aktar / Dönüştür") {
                    Button("Sayfaları PNG olarak…") { model.exportImages("png") }
                    Button("Sayfaları JPG olarak…") { model.exportImages("jpg") }
                    Button("Metin (TXT) olarak…") { model.exportText() }
                    Menu("Diğer biçimler (kaydedilmiş dosyadan)") {
                        ForEach(["docx", "pptx", "xlsx", "pages", "epub", "md"], id: \.self) { f in
                            Button(f.uppercased()) { model.convertWithNashi(f) }
                        }
                    }
                }
            } label: { Label("Belge", systemImage: "doc.badge.gearshape") }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(model.busy != nil)
            HStack(spacing: 2) {
                Button { model.pdfView?.zoomOut(nil) } label: { Image(systemName: "minus.magnifyingglass") }
                    .keyboardShortcut("-", modifiers: .command).help("Uzaklaştır (⌘-)")
                Button { model.pdfView?.autoScales = true } label: { Image(systemName: "arrow.up.left.and.down.right.magnifyingglass") }
                    .help("Pencereye sığdır")
                Button { model.pdfView?.zoomIn(nil) } label: { Image(systemName: "plus.magnifyingglass") }
                    .keyboardShortcut("+", modifiers: .command).help("Yakınlaştır (⌘+)")
            }
            Button { model.prepareSave() } label: { Label("Kaydet…", systemImage: "square.and.arrow.down") }
                .keyboardShortcut("s", modifiers: .command)
                .buttonStyle(.borderedProminent)
                .disabled(model.busy != nil)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(.bar)
    }

    private func toolGroup(_ title: String, color: Color, _ tools: [PDFEditorModel.Tool]) -> some View {
        VStack(spacing: 1) {
            Text(title).font(.system(size: 8.5, weight: .semibold)).tracking(0.6).foregroundStyle(color)
            HStack(spacing: 2) { toolButtons(tools) }
        }
    }

    @ViewBuilder private func toolButtons(_ tools: [PDFEditorModel.Tool]) -> some View {
            ForEach(tools) { tool in
                Button { model.tool = tool } label: {
                    Image(systemName: tool.symbol)
                        .frame(width: 26, height: 24)
                        .background(RoundedRectangle(cornerRadius: 5).fill(model.tool == tool ? Color.accentColor.opacity(0.22) : .clear))
                        .foregroundStyle(model.tool == tool ? Color.accentColor : .primary)
                }
                .help(tool.title + (tool.changesContent ? " — PDF içeriğini değiştirir" : tool == .select ? "" : " — açıklama katmanı"))
            }
    }
}

// MARK: - Sayfa kenar çubuğu

private struct PageSidebar: View {
    @ObservedObject var model: PDFEditorModel

    var body: some View {
        VStack(spacing: 0) {
            List(selection: $model.selectedPages) {
                ForEach(0..<model.pageCount, id: \.self) { index in
                    VStack(spacing: 3) {
                        if let image = model.thumbnail(index) {
                            Image(nsImage: image).resizable().scaledToFit()
                                .frame(maxHeight: 150)
                                .shadow(color: .black.opacity(0.25), radius: 1.5, y: 1)
                        }
                        Text("\(index + 1)").font(.caption).foregroundStyle(index == model.currentPage ? .primary : .secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .tag(index)
                    .contextMenu { pageMenu }
                }
                .onMove { model.move(from: $0, to: $1) }
            }
            .listStyle(.sidebar)
            .id(model.revision)
            .onChange(of: model.selectedPages) { _, pages in
                if pages.count == 1, let p = pages.first, p != model.currentPage { model.go(to: p) }
            }
            Divider()
            HStack(spacing: 2) {
                Button { model.rotate(-90) } label: { Image(systemName: "rotate.left") }.help("Sola döndür")
                Button { model.rotate(90) } label: { Image(systemName: "rotate.right") }.help("Sağa döndür")
                Button { model.insertBlank() } label: { Image(systemName: "doc.badge.plus") }.help("Boş sayfa ekle")
                Menu { pageMenu } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).fixedSize().help("Diğer sayfa işlemleri")
                Spacer()
                Button { model.deletePages() } label: { Image(systemName: "trash") }
                    .help("Seçili sayfaları sil").disabled(model.pageCount <= 1)
            }
            .buttonStyle(.borderless)
            .padding(6)
        }
    }

    @ViewBuilder private var pageMenu: some View {
        Button("Sola döndür") { model.rotate(-90) }
        Button("Sağa döndür") { model.rotate(90) }
        Button("Çoğalt") { model.duplicate() }
        Button("Sonrasına boş sayfa ekle") { model.insertBlank() }
        Button("Dosyadan sayfa ekle…") { model.insertFromFile() }
        Divider()
        Button("Seçili sayfaları ayrı PDF olarak kaydet…") { model.extractSelected() }
        Divider()
        Button("Sil", role: .destructive) { model.deletePages() }.disabled(model.pageCount <= 1)
    }
}

// MARK: - Bildirim ve meşguliyet

private struct BannerView: View {
    let banner: PDFEditorModel.Banner
    let close: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).foregroundStyle(tint)
            Text(banner.text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(action: close) { Image(systemName: "xmark").font(.caption) }.buttonStyle(.borderless)
        }
        .padding(10)
        .frame(maxWidth: 620)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(tint.opacity(0.5)))
    }

    private var icon: String {
        switch banner.kind {
        case .info: "info.circle.fill"
        case .success: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .error: "xmark.octagon.fill"
        }
    }

    private var tint: Color {
        switch banner.kind {
        case .info: .blue
        case .success: .green
        case .warning: .orange
        case .error: .red
        }
    }
}

private struct BusyOverlay: View {
    let busy: PDFEditorModel.Busy

    var body: some View {
        ZStack {
            Color.black.opacity(0.18)
            VStack(spacing: 12) {
                Text(busy.title).font(.headline)
                if let p = busy.progress {
                    ProgressView(value: p).frame(width: 260)
                    Text("%\(Int(p * 100))").monospacedDigit().foregroundStyle(.secondary)
                } else {
                    ProgressView()
                }
                Button("İptal") { busy.token.cancel() }.keyboardShortcut(.cancelAction)
            }
            .padding(24)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        }
    }
}

// MARK: - Kaydet

private struct SaveSheet: View {
    @ObservedObject var model: PDFEditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Kaydet").font(.title2.bold())
            Text("Ortadaki görünüm kaydedilecek halin önizlemesidir. Dosya yeni bir adla kaydedilir; orijinal \"\(model.copy.sourceURL.lastPathComponent)\" değişmez.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            GroupBox("Değişiklikler (\(model.copy.changes.count))") {
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        if model.copy.changes.isEmpty { Text("Değişiklik yok.").foregroundStyle(.secondary) }
                        ForEach(Array(model.copy.changes.enumerated()), id: \.offset) { i, label in
                            Text("\(i + 1). \(label)")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 120)
            }
            LabeledContent("Sayfa", value: "\(model.pageCount)")
            LabeledContent("Boyut (şifresiz)", value: ByteCountFormatter.string(fromByteCount: Int64(model.copy.data.count), countStyle: .file))
            Toggle("PDF'i şifreyle koru", isOn: $model.encryptOnSave)
            if model.encryptOnSave {
                SecureField("Şifre", text: $model.savePassword).textFieldStyle(.roundedBorder)
                if model.copy.wasEncrypted { Text("Kaynak dosyanın şifresi önceden dolduruldu.").font(.caption).foregroundStyle(.secondary) }
            } else if model.copy.wasEncrypted {
                Label("Kaynak şifreliydi; bu ayarla şifresiz kaydedilir.", systemImage: "lock.open").font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("Vazgeç") { model.showSaveSheet = false }.keyboardShortcut(.cancelAction)
                Button("Farklı Kaydet…") { model.save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.encryptOnSave && model.savePassword.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

// MARK: - Sıkıştır

private struct CompressSheet: View {
    @ObservedObject var model: PDFEditorModel
    @State private var preset = 1
    @State private var settings = PDFCompressionSettings.presets[1].settings

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("PDF'i sıkıştır").font(.title2.bold())
            Text("Belgedeki görseller yeniden JPEG olarak kodlanır ve gerekiyorsa küçültülür. Metin, yazı tipleri ve çizimler değişmez; saydam görsellere dokunulmaz. Sonucu kaydetmeden önce görebilir, beğenmezseniz geri alabilirsiniz.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Picker("Profil", selection: $preset) {
                ForEach(PDFCompressionSettings.presets.indices, id: \.self) { Text(PDFCompressionSettings.presets[$0].name).tag($0) }
            }
            .onChange(of: preset) { _, i in settings = PDFCompressionSettings.presets[i].settings }
            LabeledContent("JPEG kalitesi") {
                HStack { Slider(value: $settings.quality, in: 0.2...0.95); Text("%\(Int(settings.quality * 100))").monospacedDigit().frame(width: 40) }
            }
            LabeledContent("En yüksek çözünürlük") {
                Picker("", selection: $settings.maxDPI) {
                    ForEach([72.0, 110, 150, 200, 300], id: \.self) { Text("\(Int($0)) dpi").tag($0) }
                }.labelsHidden().frame(width: 110)
            }
            HStack {
                Spacer()
                Button("Vazgeç") { model.showCompressSheet = false }.keyboardShortcut(.cancelAction)
                Button("Sıkıştır") {
                    model.showCompressSheet = false
                    model.compress(settings)
                }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}
