import AppKit
import PDFKit
import SwiftUI
import MySettingsKit

/// Araca göre fareyi işleyen PDFView. Çizim önizlemeleri ve düzenlenebilir metin kutuları
/// tıklamaları engellemeyen bir üst katmanda (overlay) çizilir.
final class EditorPDFView: PDFView {
    weak var model: PDFEditorModel?
    let overlay = EditorOverlay()

    private var dragPage: PDFPage?
    private var dragStart: CGPoint?
    private(set) var dragCurrent: CGPoint?
    private(set) var inkPoints: [CGPoint] = []
    var activeDragPage: PDFPage? { dragPage }
    var activeDragStart: CGPoint? { dragStart }

    override init(frame: NSRect) {
        super.init(frame: frame)
        overlay.pdfView = self
        overlay.frame = bounds
        overlay.autoresizingMask = [.width, .height]
        addSubview(overlay, positioned: .above, relativeTo: nil)
        let center = NotificationCenter.default
        for name in [Notification.Name.PDFViewScaleChanged, .PDFViewPageChanged, .PDFViewDocumentChanged, .PDFViewDisplayModeChanged] {
            center.addObserver(self, selector: #selector(refreshOverlay), name: name, object: self)
        }
        center.addObserver(self, selector: #selector(pageChanged), name: .PDFViewPageChanged, object: self)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let clip = documentView?.enclosingScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(refreshOverlay), name: NSView.boundsDidChangeNotification, object: clip)
        }
        // Üst katman her zaman en üstte kalsın (PDFView alt görünümlerini yeniden kurabiliyor).
        addSubview(overlay, positioned: .above, relativeTo: nil)
    }

    @objc func refreshOverlay() { overlay.needsDisplay = true }

    @objc private func pageChanged() {
        guard let model, let page = currentPage, let document else { return }
        let index = document.index(for: page)
        if model.currentPage != index { model.currentPage = index }
    }

    override func layout() {
        super.layout()
        overlay.frame = bounds
    }

    // MARK: İmleç

    override func mouseMoved(with event: NSEvent) {
        guard let tool = model?.tool, tool.customMouse else { super.mouseMoved(with: event); return }
        if tool == .editText {
            let (page, point) = location(event)
            if let page, let model, model.textItem(at: point, page: document!.index(for: page)) != nil {
                NSCursor.pointingHand.set(); return
            }
            NSCursor.arrow.set()
        } else {
            NSCursor.crosshair.set()
        }
    }

    // MARK: Fare

    private func location(_ event: NSEvent) -> (PDFPage?, CGPoint) {
        let p = convert(event.locationInWindow, from: nil)
        guard let page = page(for: p, nearest: true) else { return (nil, .zero) }
        return (page, convert(p, to: page))
    }

    override func mouseDown(with event: NSEvent) {
        guard let model, model.tool.customMouse, model.busy == nil else { super.mouseDown(with: event); return }
        window?.makeFirstResponder(self)
        let (page, point) = location(event)
        guard let page, let document else { return }
        let index = document.index(for: page)
        switch model.tool {
        case .editText:
            model.selectedText = model.textItem(at: point, page: index)
            if model.selectedText == nil { model.say(.info, "Burada düzenlenebilir metin yok. Mavi kutulu bir metne tıklayın; taranmış sayfalarda önce OCR gerekir.") }
            overlay.needsDisplay = true
        case .addText:
            model.addText(at: point, page: index)
        case .note:
            model.addNote(at: point, page: page)
        default:
            dragPage = page
            dragStart = point
            dragCurrent = point
            inkPoints = [point]
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard model?.tool.customMouse == true, let page = dragPage else { super.mouseDragged(with: event); return }
        let p = convert(convert(event.locationInWindow, from: nil), to: page)
        let box = page.bounds(for: .cropBox)
        let clamped = CGPoint(x: min(max(p.x, box.minX), box.maxX), y: min(max(p.y, box.minY), box.maxY))
        dragCurrent = clamped
        if model?.tool == .ink { inkPoints.append(clamped) }
        overlay.needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let model else { super.mouseUp(with: event); return }
        if !model.tool.customMouse {
            super.mouseUp(with: event)
            if [.highlight, .underline, .strike].contains(model.tool), let selection = currentSelection,
               !(selection.string ?? "").isEmpty {
                model.addMarkup(selection)
                clearSelection()
            }
            return
        }
        defer {
            dragPage = nil; dragStart = nil; dragCurrent = nil; inkPoints = []
            overlay.needsDisplay = true
        }
        guard let page = dragPage, let start = dragStart, let end = dragCurrent, let document else { return }
        let rect = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
        let index = document.index(for: page)
        switch model.tool {
        case .redact: model.addRedaction(rect, page: index)
        case .image: model.placeImage(in: rect, page: index)
        case .textBox, .rectangle, .ellipse: model.addShape(rect, page: page)
        case .line, .arrow: model.addLine(from: start, to: end, page: page)
        case .ink: model.addInk(inkPoints, page: page)
        default: break
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, let model, model.tool != .select {  // Esc
            model.tool = .select
            return
        }
        super.keyDown(with: event)
    }
}

/// Tıklamaları geçiren çizim katmanı.
final class EditorOverlay: NSView {
    weak var pdfView: EditorPDFView?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isOpaque: Bool { false }

    private func viewRect(_ rect: CGRect, on page: PDFPage) -> CGRect? {
        guard let pdfView else { return nil }
        return convert(pdfView.convert(rect, from: page), from: pdfView)
    }

    private func viewPoint(_ point: CGPoint, on page: PDFPage) -> CGPoint? {
        guard let pdfView else { return nil }
        return convert(pdfView.convert(point, from: page), from: pdfView)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let pdfView, let model = pdfView.model, let document = pdfView.document else { return }
        let visible = pdfView.visiblePages

        // Düzenlenebilir gerçek metinler.
        if model.tool == .editText {
            for page in visible {
                let index = document.index(for: page)
                for item in model.textItems(page: index) {
                    guard let r = viewRect(item.bounds, on: page)?.insetBy(dx: -1, dy: -1) else { continue }
                    let path = NSBezierPath(rect: r)
                    if item.id == model.selectedText?.id {
                        NSColor.controlAccentColor.withAlphaComponent(0.25).setFill(); path.fill()
                        NSColor.controlAccentColor.setStroke(); path.lineWidth = 2; path.stroke()
                    } else {
                        NSColor.systemBlue.withAlphaComponent(0.55).setStroke(); path.lineWidth = 0.8; path.stroke()
                    }
                }
            }
        }

        // Bekleyen karartma alanları.
        for page in visible {
            for rect in model.pendingRedactions[document.index(for: page)] ?? [] {
                guard let r = viewRect(rect, on: page) else { continue }
                let path = NSBezierPath(rect: r)
                NSColor.systemRed.withAlphaComponent(0.25).setFill(); path.fill()
                NSColor.systemRed.setStroke(); path.lineWidth = 1.5
                path.setLineDash([5, 3], count: 2, phase: 0); path.stroke()
            }
        }

        // Sürükleme önizlemesi.
        guard let page = pdfView.activeDragPage, let start = pdfView.activeDragStart, let end = pdfView.dragCurrent,
              let a = viewPoint(start, on: page), let b = viewPoint(end, on: page) else { return }
        let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
        let color = NSColor(model.color)
        switch model.tool {
        case .redact:
            NSColor.systemRed.withAlphaComponent(0.3).setFill(); NSBezierPath(rect: rect).fill()
            NSColor.systemRed.setStroke(); NSBezierPath(rect: rect).stroke()
        case .image, .textBox:
            let path = NSBezierPath(rect: rect)
            path.setLineDash([4, 3], count: 2, phase: 0)
            NSColor.controlAccentColor.setStroke(); path.stroke()
            if model.tool == .image, let image = model.placingImage {
                let aspect = image.size.width / max(image.size.height, 1)
                var r = rect
                if r.width / max(r.height, 1) > aspect { r.size.width = r.height * aspect } else { r.size.height = r.width / aspect }
                r.origin.y = rect.maxY - r.height
                image.draw(in: r, from: .zero, operation: .sourceOver, fraction: 0.7)
            }
        case .rectangle, .ellipse:
            let path = model.tool == .rectangle ? NSBezierPath(rect: rect) : NSBezierPath(ovalIn: rect)
            path.lineWidth = model.lineWidth * pdfView.scaleFactor
            if model.fillShapes { color.withAlphaComponent(0.3).setFill(); path.fill() }
            color.setStroke(); path.stroke()
        case .line, .arrow:
            let path = NSBezierPath(); path.move(to: a); path.line(to: b)
            path.lineWidth = model.lineWidth * pdfView.scaleFactor
            color.setStroke(); path.stroke()
        case .ink:
            let points = pdfView.inkPoints.compactMap { viewPoint($0, on: page) }
            guard let first = points.first else { return }
            let path = NSBezierPath(); path.move(to: first)
            points.dropFirst().forEach { path.line(to: $0) }
            path.lineWidth = model.lineWidth * pdfView.scaleFactor
            path.lineCapStyle = .round; path.lineJoinStyle = .round
            color.setStroke(); path.stroke()
        default: break
        }
    }
}

struct PDFCanvas: NSViewRepresentable {
    @ObservedObject var model: PDFEditorModel

    func makeNSView(context: Context) -> EditorPDFView {
        let view = EditorPDFView(frame: .zero)
        view.model = model
        view.document = model.document
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = true
        view.backgroundColor = .underPageBackgroundColor
        model.pdfView = view
        return view
    }

    func updateNSView(_ view: EditorPDFView, context: Context) {
        if view.document !== model.document { view.document = model.document }
        view.overlay.needsDisplay = true
    }
}
