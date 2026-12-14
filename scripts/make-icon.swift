// Uygulama simgesini (Resources/AppIcon.icns) üretir: swift scripts/make-icon.swift
import AppKit

func render(_ size: Int) -> Data {
    let s = CGFloat(size)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    // macOS simge ızgarası: 1024'te 824'lük yuvarlak kare, kenarda boşluk.
    let inset = s * 100 / 1024
    let rect = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let path = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225)
    // Yarı saydam mor zemin: arkadaki masaüstü/Dock görünür; ince açık kenar şekli belli eder.
    NSGradient(colors: [NSColor(calibratedRed: 0.36, green: 0.42, blue: 0.98, alpha: 0.38),
                        NSColor(calibratedRed: 0.62, green: 0.30, blue: 0.93, alpha: 0.38)])!.draw(in: path, angle: -90)
    NSColor.white.withAlphaComponent(0.35).setStroke()
    let border = NSBezierPath(roundedRect: rect.insetBy(dx: s * 0.004, dy: s * 0.004),
                              xRadius: rect.width * 0.225, yRadius: rect.width * 0.225)
    border.lineWidth = max(1, s * 0.008)
    border.stroke()
    // Üç ayar sürgüsü.
    let lineWidth = rect.width * 0.07
    let knob = rect.width * 0.17
    let positions: [CGFloat] = [0.68, 0.32, 0.56]
    for (i, p) in positions.enumerated() {
        let y = rect.minY + rect.height * (0.72 - CGFloat(i) * 0.22)
        let x0 = rect.minX + rect.width * 0.2, x1 = rect.maxX - rect.width * 0.2
        NSColor.white.withAlphaComponent(0.55).setStroke()
        let line = NSBezierPath(); line.lineWidth = lineWidth; line.lineCapStyle = .round
        line.move(to: NSPoint(x: x0, y: y)); line.line(to: NSPoint(x: x1, y: y)); line.stroke()
        let cx = x0 + (x1 - x0) * p
        NSColor.white.setFill()
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(calibratedRed: 0.25, green: 0.15, blue: 0.5, alpha: 0.45)
        shadow.shadowBlurRadius = s * 0.025
        shadow.shadowOffset = NSSize(width: 0, height: -s * 0.006)
        shadow.set()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(ovalIn: NSRect(x: cx - knob / 2, y: y - knob / 2, width: knob, height: knob)).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let set = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset")
try? FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try! render(base).write(to: set.appendingPathComponent("icon_\(base)x\(base).png"))
    try! render(base * 2).write(to: set.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
