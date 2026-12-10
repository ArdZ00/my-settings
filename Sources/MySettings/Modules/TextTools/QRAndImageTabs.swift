import SwiftUI
import MySettingsKit

// MARK: - QR kod

struct QRTab: View {
    @ObservedObject var model: TextToolsModel
    @State private var showPassword = false
    @State private var note: String?

    var body: some View {
        HStack(spacing: 0) {
            Form {
                Section("İçerik") {
                    Picker("Tür", selection: $model.qrKind) {
                        ForEach(TextToolsModel.QRKind.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    switch model.qrKind {
                    case .text:
                        TextEditor(text: $model.qrText)
                            .font(.system(size: 13))
                            .frame(minHeight: 80, maxHeight: 140)
                        Text("\(model.qrText.utf8.count) bayt").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    case .wifi:
                        TextField("Ağ adı (SSID)", text: $model.wifiName)
                        HStack {
                            if showPassword { TextField("Şifre", text: $model.wifiPassword) }
                            else { SecureField("Şifre", text: $model.wifiPassword) }
                            Button { showPassword.toggle() } label: { Image(systemName: showPassword ? "eye.slash" : "eye") }
                                .buttonStyle(.borderless)
                        }
                        Toggle("Gizli ağ", isOn: $model.wifiHidden)
                        Text("Şifre yalnızca QR görüntüsünde yer alır; My Settings onu saklamaz.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section("Görünüm") {
                    Picker("Hata düzeltme", selection: $model.qrCorrection) {
                        ForEach(QRCorrection.allCases) { Text($0.title).tag($0) }
                    }
                    LabeledContent("Modül boyutu") {
                        HStack {
                            Slider(value: $model.qrModule, in: 2...40)
                            Text("\(Int(model.qrModule.rounded())) px").monospacedDigit().frame(width: 48, alignment: .trailing)
                        }
                    }
                    ColorPicker("Ön plan", selection: $model.qrForeground, supportsOpacity: false)
                    Toggle("Saydam arka plan", isOn: $model.qrTransparent)
                    if !model.qrTransparent {
                        ColorPicker("Arka plan", selection: $model.qrBackground, supportsOpacity: false)
                    }
                }
            }
            .formStyle(.grouped)
            .frame(width: 380)

            Divider()

            VStack(spacing: 14) {
                switch model.qrImage() {
                case .success(let image):
                    Spacer()
                    CheckerImage(image: image, maxSide: 360)
                    Text("\(image.width) × \(image.height) piksel").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    HStack {
                        Button { Clipboard.copy(image); note = "Panoya kopyalandı." } label: { Label("Kopyala", systemImage: "doc.on.doc") }
                        Button { model.saveImage(image, name: "QR kod") } label: { Label("PNG kaydet…", systemImage: "square.and.arrow.down") }
                            .keyboardShortcut("s")
                    }
                    NoteLine(text: note)
                    Spacer()
                case .failure(let error):
                    Spacer()
                    Image(systemName: "qrcode").font(.system(size: 64)).foregroundStyle(.quaternary)
                    NoteLine(text: error.localizedDescription, isError: !model.qrPayload.isEmpty)
                    Spacer()
                }
            }
            .frame(maxWidth: .infinity)
            .padding()
        }
        .onChange(of: model.qrPayload) { _, _ in note = nil }
    }
}

/// Saydam alanları dama deseniyle gösteren önizleme.
struct CheckerImage: View {
    let image: CGImage
    let maxSide: CGFloat

    var body: some View {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let scale = min(1, maxSide / max(w, h))
        Image(decorative: image, scale: 1)
            .resizable()
            .interpolation(scale < 1 ? .medium : .none)
            .frame(width: w * scale, height: h * scale)
            .background(Checkerboard())
            .overlay(Rectangle().stroke(.separator))
    }
}

struct Checkerboard: View {
    var body: some View {
        Canvas { context, size in
            let s: CGFloat = 8
            for y in stride(from: 0, to: size.height, by: s) {
                for x in stride(from: 0, to: size.width, by: s) where (Int(x / s) + Int(y / s)) % 2 == 0 {
                    context.fill(Path(CGRect(x: x, y: y, width: s, height: s)), with: .color(.gray.opacity(0.18)))
                }
            }
        }
    }
}

// MARK: - Metinden görsel

struct TextImageTab: View {
    @ObservedObject var model: TextToolsModel
    @State private var families: [String] = []
    @State private var note: String?

    var body: some View {
        HStack(spacing: 0) {
            Form {
                Section("Metin") {
                    TextEditor(text: $model.imageText)
                        .font(.system(size: 13))
                        .frame(minHeight: 70, maxHeight: 120)
                }
                Section("Yazı") {
                    Picker("Yazı tipi", selection: $model.imageStyle.fontName) {
                        ForEach(families, id: \.self) { Text($0).tag($0) }
                    }
                    LabeledContent("Boyut") {
                        HStack {
                            Slider(value: Binding(get: { model.imageStyle.fontSize }, set: { model.imageStyle.fontSize = $0.rounded() }), in: 8...200)
                            Text("\(Int(model.imageStyle.fontSize)) pt").monospacedDigit().frame(width: 52, alignment: .trailing)
                        }
                    }
                    HStack {
                        Toggle("Kalın", isOn: $model.imageStyle.bold).toggleStyle(.checkbox)
                        Toggle("İtalik", isOn: $model.imageStyle.italic).toggleStyle(.checkbox)
                        Spacer()
                        Picker("", selection: $model.imageStyle.alignment) {
                            Image(systemName: "text.alignleft").tag(TextImageStyle.Alignment.left)
                            Image(systemName: "text.aligncenter").tag(TextImageStyle.Alignment.center)
                            Image(systemName: "text.alignright").tag(TextImageStyle.Alignment.right)
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                    }
                    ColorPicker("Renk", selection: $model.imageColor)
                }
                Section("Sayfa") {
                    Toggle("Saydam arka plan", isOn: $model.imageTransparent)
                    if !model.imageTransparent { ColorPicker("Arka plan", selection: $model.imageBackground) }
                    LabeledContent("Kenar boşluğu") {
                        HStack {
                            Slider(value: $model.imageStyle.padding, in: 0...120)
                            Text("\(Int(model.imageStyle.padding.rounded()))").monospacedDigit().frame(width: 36, alignment: .trailing)
                        }
                    }
                    Toggle("Satırları genişliğe göre kaydır", isOn: $model.imageWrap)
                    if model.imageWrap {
                        LabeledContent("Genişlik") {
                            HStack {
                                Slider(value: $model.imageWrapWidth, in: 100...2000)
                                Text("\(Int(model.imageWrapWidth))").monospacedDigit().frame(width: 44, alignment: .trailing)
                            }
                        }
                    }
                    Picker("Çözünürlük", selection: $model.imageStyle.scale) {
                        Text("1×").tag(1.0); Text("2× (Retina)").tag(2.0); Text("3×").tag(3.0)
                    }
                    .pickerStyle(.segmented)
                }
            }
            .formStyle(.grouped)
            .frame(width: 380)

            Divider()

            VStack(spacing: 14) {
                switch Result(catching: { try TextImageRenderer.render(model.imageText, style: model.effectiveImageStyle) }) {
                case .success(let image):
                    Spacer()
                    CheckerImage(image: image, maxSide: 520)
                    Text("\(image.width) × \(image.height) piksel").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    HStack {
                        Button { Clipboard.copy(image); note = "Panoya kopyalandı." } label: { Label("Kopyala", systemImage: "doc.on.doc") }
                        Button { model.saveImage(image, name: "Metin", dpi: 72 * model.imageStyle.scale) } label: { Label("PNG kaydet…", systemImage: "square.and.arrow.down") }
                            .keyboardShortcut("s")
                    }
                    NoteLine(text: note)
                    Spacer()
                case .failure(let error):
                    Spacer()
                    NoteLine(text: error.localizedDescription, isError: true)
                    Spacer()
                }
            }
            .frame(maxWidth: .infinity)
            .padding()
        }
        .onAppear {
            if families.isEmpty {
                families = TextImageRenderer.fontFamilies()
                if !families.contains(model.imageStyle.fontName) { families.insert(model.imageStyle.fontName, at: 0) }
            }
        }
        .onChange(of: model.imageText) { _, _ in note = nil }
    }
}
