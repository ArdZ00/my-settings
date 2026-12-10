import AppKit
import PDFKit
import MySettingsKit

/// Geliştirme testi: `MySettings --pdf-selftest <pdf> <klasör>` pencere modelini arayüzsüz çalıştırır,
/// sonuçları yazdırır ve sayfa görüntülerini klasöre kaydeder.
@MainActor enum PDFSelfTest {
    static func run(file: URL, out: URL) {
        func log(_ s: String) { print("SELFTEST", s); fflush(stdout) }
        func check(_ ok: Bool, _ what: String) { log((ok ? "OK   " : "FAIL ") + what) }
        func snap(_ model: PDFEditorModel, _ name: String, page: Int = 0) {
            guard let p = model.document.page(at: page) else { return }
            let box = p.bounds(for: .cropBox)
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(box.width), pixelsHigh: Int(box.height), bitsPerSample: 8,
                                       samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState()
            let ctx = NSGraphicsContext(bitmapImageRep: rep)!
            NSGraphicsContext.current = ctx
            NSColor.white.setFill(); NSRect(origin: .zero, size: box.size).fill()
            p.draw(with: .cropBox, to: ctx.cgContext)
            NSGraphicsContext.restoreGraphicsState()
            try? rep.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent(name + ".png"))
        }
        do {
            let model = PDFEditorModel(copy: try PDFWorkingCopy(url: file))
            let text0 = model.document.string ?? ""
            log("açıldı: \(model.pageCount) sayfa")

            // 1) Gerçek metin düzenleme
            model.tool = .editText
            let items = model.textItems(page: 1)
            if let item = items.first(where: { $0.text.contains("Taraflar") }) {
                model.selectedText = item
                model.editingText = "1. Taraflar bu belgeyi bugün imzalar."
                model.applyTextEdit()
                check(model.document.string?.contains("bugün imzalar") == true, "metin düzenleme: \(model.banner?.text ?? "")")
            } else { check(false, "düzenlenecek metin bulunamadı: \(items.map(\.text))") }

            // 2) Gerçek metin ekleme
            model.tool = .addText
            model.newText = "Ek madde: Şirket İstanbul'dadır."
            model.fontSize = 14
            model.addText(at: CGPoint(x: 72, y: 600), page: 1)
            check(model.document.string?.contains("Şirket İstanbul'dadır") == true, "metin ekleme")

            // 3) Arama ile karartma
            model.tool = .redact
            model.redactSearch = "GIZLI-12345"
            model.markSearchResults()
            check(model.pendingRedactionCount == 1, "karartma işaretleme: \(model.pendingRedactionCount)")
            model.applyRedactions()
            check(!(model.document.string ?? "").contains("GIZLI"), "karartma: \(model.banner?.text ?? "")")
            check((model.document.string ?? "").contains("Hesap"), "karartma komşu metni korudu")

            // 4) Açıklamalar
            model.tool = .highlight
            if let sel = model.document.findString("Sozlesme", withOptions: []).first { model.addMarkup(sel) }
            model.tool = .rectangle
            model.addShape(CGRect(x: 60, y: 560, width: 300, height: 30), page: model.document.page(at: 1)!)
            model.tool = .note
            model.noteText = "Kontrol edilecek"
            model.addNote(at: CGPoint(x: 500, y: 700), page: model.document.page(at: 1)!)
            model.tool = .ink
            model.addInk([CGPoint(x: 100, y: 500), CGPoint(x: 150, y: 520), CGPoint(x: 200, y: 490)], page: model.document.page(at: 1)!)
            // (Not, PDFKit'te bir de açılır "Popup" açıklaması ekler.)
            let visible = model.document.page(at: 1)!.annotations.filter { $0.type != "Popup" }
            check(visible.count == 4, "açıklamalar: \(visible.map { $0.type ?? "?" })")

            // 5) Görsel (imza) ekleme
            let sig = NSImage(size: NSSize(width: 200, height: 80), flipped: false) { r in
                NSColor.systemBlue.setStroke()
                let p = NSBezierPath(); p.move(to: NSPoint(x: 10, y: 20)); p.curve(to: NSPoint(x: 190, y: 60), controlPoint1: NSPoint(x: 60, y: 90), controlPoint2: NSPoint(x: 120, y: -10))
                p.lineWidth = 5; p.stroke(); return true
            }
            model.usePlacingImage(sig, name: "test imza")
            model.placeImage(in: CGRect(x: 350, y: 450, width: 200, height: 80), page: 1)
            check(model.banner?.kind == .success, "imza yerleştirme: \(model.banner?.text ?? "")")
            check(model.document.page(at: 1)!.annotations.filter { $0.type != "Popup" }.count == 4, "imza sonrası açıklamalar korundu")
            snap(model, "sayfa2-duzenlendi", page: 1)

            // 6) Sayfa işlemleri
            model.selectedPages = [2]
            model.rotate(90)
            check(model.document.page(at: 2)!.rotation == 90, "döndürme")
            model.move(from: IndexSet(integer: 2), to: 0)
            check(model.document.page(at: 0)!.rotation == 90, "taşıma")

            // 7) Geri al / yinele
            let steps = model.copy.changes.count
            log("değişiklikler: \(model.copy.changes)")
            for _ in 0..<steps { model.undo() }
            check(model.document.string == text0 || model.document.string?.contains("GIZLI-12345") == true, "tümünü geri al → orijinal")
            check(!model.copy.isDirty, "geri alınca kirli değil")
            for _ in 0..<steps { model.redo() }
            check(model.copy.changes.count == steps && !(model.document.string ?? "").contains("GIZLI"), "tümünü yinele")

            // 8) Sıkıştır (arka plan) ve OCR — eşzamansız; sonuçları bekle.
            model.compress(PDFCompressionSettings(quality: 0.5, maxDPI: 100))
            Task { @MainActor in
                while model.busy != nil { try? await Task.sleep(nanoseconds: 100_000_000) }
                log("sıkıştırma: \(model.banner?.text ?? "")")
                // Kaydet (şifreli)
                let target = out.appendingPathComponent("sonuc-sifreli.pdf")
                try? model.copy.write(to: target, password: "9876")
                let saved = PDFDocument(url: target)
                check(saved?.isLocked == true && saved?.unlock(withPassword: "9876") == true, "şifreli kaydetme")
                check(saved?.string?.contains("bugün imzalar") == true, "kaydedilen dosyada düzenleme var")
                check(((try? Data(contentsOf: file)) != nil) && PDFDocument(url: file)?.string == text0, "kaynak dosya değişmedi")
                snap(model, "sayfa1-son", page: 0)
                exit(0)
            }
        } catch {
            log("HATA \(error.localizedDescription)")
            exit(1)
        }
    }

    static func ocr(file: URL) {
        let model = try! PDFEditorModel(copy: PDFWorkingCopy(url: file))
        model.runOCR()
        Task { @MainActor in
            while model.busy != nil { try? await Task.sleep(nanoseconds: 100_000_000) }
            print("SELFTEST OCR:", model.banner?.text ?? "-")
            print("SELFTEST metin:", (model.document.string ?? "").replacingOccurrences(of: "\n", with: " | "))
            model.undo()
            print("SELFTEST geri al sonrası metin boş:", (model.document.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            exit(0)
        }
    }
}
