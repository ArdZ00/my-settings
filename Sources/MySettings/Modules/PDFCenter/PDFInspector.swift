import SwiftUI
import PDFKit
import MySettingsKit

/// Sağ panel: seçili aracın ayarları ve belge bilgileri.
struct PDFInspector: View {
    @ObservedObject var model: PDFEditorModel

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            Form {
                switch model.tool {
                case .select: documentSection
                case .editText: editTextSection
                case .addText: addTextSection
                case .redact: redactSection
                case .image: imageSection
                case .highlight, .underline, .strike: markupSection
                case .note: noteSection
                case .textBox: textBoxSection
                case .rectangle, .ellipse, .line, .arrow, .ink: shapeSection
                }
            }
            .formStyle(.grouped)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: model.tool.symbol).font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.tool.title).font(.headline)
                if model.tool != .select {
                    Text(model.tool.changesContent ? "Gerçek içerik: PDF'in kendi metni/görseli değişir" : "Görsel katman: açıklama eklenir, alttaki içerik değişmez")
                        .font(.caption)
                        .foregroundStyle(model.tool.changesContent ? .green : .orange)
                }
            }
            Spacer()
        }
        .padding(10)
    }

    // MARK: Seç

    @ViewBuilder private var documentSection: some View {
        Section("Belge") {
            LabeledContent("Dosya", value: model.copy.sourceURL.lastPathComponent)
            LabeledContent("Sayfa", value: "\(model.currentPage + 1) / \(model.pageCount)")
            LabeledContent("Boyut", value: ByteCountFormatter.string(fromByteCount: Int64(model.copy.data.count), countStyle: .file))
            if model.copy.wasEncrypted {
                Label("Kaynak şifreli; düzenleme şifresiz kopyada yapılır.", systemImage: "lock").font(.caption)
            }
            LabeledContent("Değişiklik", value: model.copy.isDirty ? "\(model.copy.changes.count) (kaydedilmedi)" : "yok")
        }
        Section("Belge bilgileri (meta veri)") {
            TextField("Başlık", text: $model.metadataDraft.title)
            TextField("Yazar", text: $model.metadataDraft.author)
            TextField("Konu", text: $model.metadataDraft.subject)
            TextField("Anahtar kelimeler", text: $model.metadataDraft.keywords)
            TextField("Oluşturan", text: $model.metadataDraft.creator)
            HStack {
                Button("Tümünü temizle") { model.metadataDraft = PDFWorkingCopy.Metadata() }
                Spacer()
                Button("Uygula") { model.applyMetadata() }
                    .disabled(model.metadataDraft == model.copy.metadata)
            }
        }
        Section {
            Text("Üstteki **İÇERİK** araçları PDF'in gerçek metnini ve görsellerini değiştirir. **KATMAN** araçları ise sayfanın üzerine açıklama (vurgu, not, şekil) ekler; bunlar Önizleme/Acrobat'ta ayrı nesne olarak görünür ve \"Belge ▸ düzleştir\" ile sayfaya gömülebilir.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Metin düzenle

    @ViewBuilder private var editTextSection: some View {
        if let item = model.selectedText {
            Section("Seçili metin (sayfa \(item.page + 1))") {
                TextEditor(text: $model.editingText)
                    .font(.body)
                    .frame(minHeight: 70, maxHeight: 140)
                LabeledContent("Orijinal yazı tipi", value: item.fontName + (item.fontEmbedded ? "" : " (gömülü değil)"))
                Picker("Yazı tipi", selection: $model.editFont) {
                    Text("Orijinali koru (mümkünse)").tag(PDFFontChoice.original)
                    Divider()
                    ForEach(PDFFontFace.all) { Text($0.name).tag(PDFFontChoice.face($0)) }
                }
                Stepper(value: $model.editSize, in: 4...200, step: 0.5) {
                    LabeledContent("Punto", value: String(format: "%.1f", model.editSize))
                }
                ColorPicker("Renk", selection: $model.editColor, supportsOpacity: false)
            }
            Section {
                HStack {
                    Button("Sil", role: .destructive) { model.deleteSelectedText() }
                    Spacer()
                    Button("Değişikliği uygula") { model.applyTextEdit() }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.editingText == item.text && abs(model.editSize - item.fontSize) < 0.05
                                  && model.editFont == .original && model.editColor.pdfColor.rgba255 == item.color.rgba255)
                }
            } footer: {
                Text("Metin PDF içeriğinde yeniden yazılır. Orijinal yazı tipi yeni harfleri içermiyorsa (gömülü alt kümelerde sık görülür) en yakın yazı tipi kullanılır ve size bildirilir.")
            }
        } else {
            Section {
                Text("Sayfada mavi kutuyla gösterilen bir metne tıklayın.")
                Text("Kutu görünmüyorsa sayfa taranmış bir görüntüdür: önce **Belge ▸ Metin tanı (OCR)** çalıştırın ya da **Metin ekle** ile yeni metin yazın.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Metin ekle

    @ViewBuilder private var addTextSection: some View {
        Section("Eklenecek metin") {
            TextEditor(text: $model.newText).frame(minHeight: 70, maxHeight: 140)
            Picker("Yazı tipi", selection: $model.fontFace) {
                ForEach(PDFFontFace.all) { Text($0.name).tag($0) }
            }
            Stepper(value: $model.fontSize, in: 4...200) { LabeledContent("Punto", value: "\(Int(model.fontSize))") }
            ColorPicker("Renk", selection: $model.textColor, supportsOpacity: false)
        }
        Section {
            Text("Sayfada metnin sol üst köşesinin geleceği yere tıklayın. Metin, yazı tipi gömülerek PDF içeriğine eklenir; Türkçe karakterler desteklenir.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Karart

    @ViewBuilder private var redactSection: some View {
        Section("İşaretle") {
            Text("Sayfada sürükleyerek alan çizin ya da metin arayın.").font(.caption).foregroundStyle(.secondary)
            TextField("Aranacak metin", text: $model.redactSearch, prompt: Text("ör. TC kimlik no"))
                .onSubmit { model.markSearchResults() }
            HStack {
                Spacer()
                Button("Tüm geçtiği yerleri işaretle") { model.markSearchResults() }.disabled(model.redactSearch.isEmpty)
            }
        }
        Section("Bekleyen alanlar: \(model.pendingRedactionCount)") {
            ForEach(model.pendingRedactions.keys.sorted(), id: \.self) { page in
                if let rects = model.pendingRedactions[page], !rects.isEmpty {
                    HStack {
                        Text("Sayfa \(page + 1): \(rects.count) alan")
                        Spacer()
                        Button { model.go(to: page) } label: { Image(systemName: "arrow.right.circle") }.buttonStyle(.borderless)
                        Button { model.pendingRedactions[page] = nil; model.pdfView?.overlay.needsDisplay = true } label: { Image(systemName: "xmark.circle") }
                            .buttonStyle(.borderless)
                    }
                }
            }
            Toggle("Belge bilgilerini de temizle (başlık, yazar…)", isOn: $model.clearMetadataOnRedact)
            HStack {
                Button("Temizle") { model.clearRedactions() }.disabled(model.pendingRedactionCount == 0)
                Spacer()
                Button("Karartmayı uygula") { model.applyRedactions() }
                    .buttonStyle(.borderedProminent).tint(.red)
                    .disabled(model.pendingRedactionCount == 0)
            }
        }
        Section {
            Label("Gerçek karartma: alanlardaki metin, görsel pikselleri, çizimler ve açıklamalar belgeden silinir, yerine siyah kutu konur. Uygulandıktan sonra bölgede metin kalmadığı doğrulanır. Kaydedilene kadar geri alınabilir; kaydedilen dosyada geri getirilemez.", systemImage: "exclamationmark.shield")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Görsel / İmza

    @ViewBuilder private var imageSection: some View {
        Section("Yerleştirilecek") {
            if let image = model.placingImage {
                HStack {
                    Image(nsImage: image).resizable().scaledToFit().frame(height: 60)
                        .background(Color.white.opacity(0.6)).border(.quaternary)
                    Text(model.placingImageName).lineLimit(2).font(.caption)
                }
                Text("Sayfada sürükleyerek alan çizin; en-boy oranı korunur.").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Henüz seçilmedi.").foregroundStyle(.secondary)
            }
            HStack {
                Button("Görsel seç…") { model.chooseImageFile() }
                Button("İmza çiz…") { model.showSignaturePad = true }
            }
        }
        if !model.savedSignatures.isEmpty {
            Section("Kayıtlı imzalar") {
                ForEach(model.savedSignatures, id: \.self) { url in
                    HStack {
                        if let image = NSImage(contentsOf: url) {
                            Image(nsImage: image).resizable().scaledToFit().frame(height: 36)
                        }
                        Spacer()
                        Button("Kullan") { if let image = NSImage(contentsOf: url) { model.usePlacingImage(image, name: "İmza") } }
                        Button { model.deleteSignature(url) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless).help("İmzayı Çöp Sepeti'ne taşı")
                    }
                }
            }
        }
        Section {
            Text("Görsel, sayfa içeriğine gerçek görsel nesnesi olarak eklenir (saydamlık korunur). İmzalar yalnızca bu Mac'te saklanır: ~/Library/Application Support/My Settings/Signatures")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Katman araçları

    @ViewBuilder private var markupSection: some View {
        Section("Renk") {
            ColorPicker("Renk", selection: $model.color, supportsOpacity: false)
            HStack {
                ForEach([Color.yellow, .green, .cyan, .pink, .orange], id: \.self) { c in
                    Button { model.color = c } label: { Circle().fill(c).frame(width: 18, height: 18) }.buttonStyle(.plain)
                }
            }
        }
        Section { Text("Sayfada metni seçin; fareyi bıraktığınızda işaretlenir. Seçilebilir metin yoksa önce OCR çalıştırın.").font(.caption).foregroundStyle(.secondary) }
    }

    @ViewBuilder private var noteSection: some View {
        Section("Not") {
            TextEditor(text: $model.noteText).frame(minHeight: 70, maxHeight: 140)
            ColorPicker("Renk", selection: $model.color, supportsOpacity: false)
        }
        Section { Text("Notun ekleneceği yere tıklayın. Not, PDF okuyucularda açılır baloncuk olarak görünür.").font(.caption).foregroundStyle(.secondary) }
    }

    @ViewBuilder private var textBoxSection: some View {
        Section("Metin kutusu") {
            TextEditor(text: $model.newText).frame(minHeight: 60, maxHeight: 120)
            Stepper(value: $model.fontSize, in: 6...96) { LabeledContent("Punto", value: "\(Int(model.fontSize))") }
            ColorPicker("Yazı rengi", selection: $model.textColor, supportsOpacity: false)
            ColorPicker("Kenar rengi", selection: $model.color, supportsOpacity: false)
            Toggle("Arka planı doldur", isOn: $model.fillShapes)
            Stepper(value: $model.lineWidth, in: 0...12, step: 0.5) { LabeledContent("Kenar kalınlığı", value: String(format: "%.1f", model.lineWidth)) }
        }
    }

    @ViewBuilder private var shapeSection: some View {
        Section("Çizim") {
            ColorPicker("Renk", selection: $model.color, supportsOpacity: false)
            Stepper(value: $model.lineWidth, in: 0.5...20, step: 0.5) { LabeledContent("Kalınlık", value: String(format: "%.1f", model.lineWidth)) }
            if model.tool == .rectangle || model.tool == .ellipse { Toggle("İçini doldur", isOn: $model.fillShapes) }
        }
    }
}

// MARK: - İmza çizme

struct SignaturePad: View {
    @ObservedObject var model: PDFEditorModel
    @State private var strokes: [[CGPoint]] = []
    @State private var current: [CGPoint] = []
    @State private var ink = Color(red: 0.05, green: 0.1, blue: 0.45)
    @State private var keep = true
    private let size = CGSize(width: 480, height: 180)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("İmza çiz").font(.title2.bold())
            Canvas { ctx, _ in
                for stroke in strokes + [current] where stroke.count > 1 {
                    var path = Path(); path.addLines(stroke)
                    ctx.stroke(path, with: .color(ink), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                }
            }
            .frame(width: size.width, height: size.height)
            .background(Color.white)
            .overlay(alignment: .bottom) { Rectangle().fill(.gray.opacity(0.4)).frame(height: 1).padding(.horizontal, 30).padding(.bottom, 40) }
            .border(.quaternary)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { current.append($0.location) }
                .onEnded { _ in strokes.append(current); current = [] })
            HStack {
                ColorPicker("Mürekkep", selection: $ink, supportsOpacity: false).fixedSize()
                Toggle("İmzayı bu Mac'te sakla", isOn: $keep)
                Spacer()
                Button("Temizle") { strokes = [] }.disabled(strokes.isEmpty)
            }
            HStack {
                Spacer()
                Button("Vazgeç") { model.showSignaturePad = false }.keyboardShortcut(.cancelAction)
                Button("Kullan") {
                    guard let image = render() else { return }
                    if keep { model.saveSignature(image) }
                    model.showSignaturePad = false
                    model.usePlacingImage(image, name: "İmza")
                }
                .keyboardShortcut(.defaultAction)
                .disabled(strokes.isEmpty)
            }
        }
        .padding(20)
    }

    /// Çizgileri saydam arka planlı, kırpılmış, 3x çözünürlüklü görüntüye çevirir.
    private func render() -> NSImage? {
        let points = strokes.flatMap { $0 }
        guard let minX = points.map(\.x).min(), let maxX = points.map(\.x).max(),
              let minY = points.map(\.y).min(), let maxY = points.map(\.y).max() else { return nil }
        let pad: CGFloat = 6, scale: CGFloat = 3
        let box = CGRect(x: minX - pad, y: minY - pad, width: maxX - minX + pad * 2, height: maxY - minY + pad * 2)
        let w = Int(box.width * scale), h = Int(box.height * scale)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        // SwiftUI koordinatları yukarıdan aşağı; görüntü aşağıdan yukarı.
        ctx.translateBy(x: -box.minX, y: box.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.setStrokeColor(NSColor(ink).cgColor)
        ctx.setLineWidth(3); ctx.setLineCap(.round); ctx.setLineJoin(.round)
        for stroke in strokes where stroke.count > 1 {
            ctx.addLines(between: stroke)
            ctx.strokePath()
        }
        guard let cg = ctx.makeImage() else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: box.width, height: box.height))
    }
}
