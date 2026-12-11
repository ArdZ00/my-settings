import AppKit
import MySettingsKit

/// Bir dilimin (ya da ortadaki diskin) içine sığdırılmış etiket: isteğe bağlı simge + satırlar.
struct WheelLabel {
    struct Line {
        let text: NSAttributedString
        var frame: CGRect
    }
    var lines: [Line]
    var iconFrame: CGRect?

    var frame: CGRect {
        lines.map(\.frame).reduce(iconFrame ?? .null) { $0.union($1) }
    }

    /// Etiketi, sözcükleri bölmeden sararak ve gerekirse yazıyı küçülterek alana sığdırır.
    /// - Parameter fits: Bir dikdörtgenin alana sığıp sığmadığını söyler.
    static func fit(_ text: String, font: NSFont, color: NSColor, icon: CGFloat?, unit: CGFloat,
                    maxWidth: CGFloat, centers: [CGPoint], fits: (CGRect) -> Bool) -> WheelLabel {
        var fallback: WheelLabel?
        // Önce tam boyut, en geniş satırla denenir; olmazsa satır daraltılır, en son yazı küçültülür.
        for shrink in stride(from: CGFloat(0), through: 0.3, by: 0.05) {
            let sized = NSFont(descriptor: font.fontDescriptor, size: font.pointSize * (1 - shrink)) ?? font
            for width in stride(from: maxWidth, through: max(24 * unit, maxWidth * 0.45), by: -6 * unit) {
                let block = layout(text, font: sized, color: color, icon: icon, unit: unit, width: width)
                if fallback == nil { fallback = block.moved(to: centers[0]) }
                for center in centers {
                    let placed = block.moved(to: center)
                    let parts = placed.lines.map(\.frame) + (placed.iconFrame.map { [$0] } ?? [])
                    if parts.allSatisfy(fits) { return placed }
                }
            }
        }
        return fallback ?? WheelLabel(lines: [], iconFrame: nil)
    }

    /// Satırları ve simgeyi (0,0) merkezli yerleştirir.
    static func layout(_ text: String, font: NSFont, color: NSColor, icon: CGFloat?,
                       unit: CGFloat, width: CGFloat) -> WheelLabel {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: style]
        var rows: [String] = []
        for paragraph in text.components(separatedBy: "\n") {
            var row = ""
            for word in paragraph.split(separator: " ").map(String.init) {
                let trial = row.isEmpty ? word : row + " " + word
                if !row.isEmpty, (trial as NSString).size(withAttributes: attributes).width > width {
                    rows.append(row); row = word
                } else {
                    row = trial
                }
            }
            rows.append(row)
        }
        let spacing = 4 * unit
        let strings = rows.map { NSAttributedString(string: $0, attributes: attributes) }
        let lineHeight = ceil(strings.first?.size().height ?? font.pointSize * 1.2)
        // Yukarıdan aşağı: simge, sonra satırlar. Koordinatlar y yukarı artar.
        var y: CGFloat = 0
        var iconFrame: CGRect?
        if let icon {
            iconFrame = CGRect(x: -icon / 2, y: y - icon, width: icon, height: icon)
            y -= icon + spacing
        }
        var lines: [Line] = []
        for string in strings {
            let width = ceil(string.size().width)
            lines.append(Line(text: string, frame: CGRect(x: -width / 2, y: y - lineHeight, width: width, height: lineHeight)))
            y -= lineHeight
        }
        return WheelLabel(lines: lines, iconFrame: iconFrame)
    }

    func moved(to point: CGPoint) -> WheelLabel {
        let box = frame
        let dx = point.x - box.midX, dy = point.y - box.midY
        return WheelLabel(lines: lines.map { Line(text: $0.text, frame: $0.frame.offsetBy(dx: dx, dy: dy)) },
                          iconFrame: iconFrame?.offsetBy(dx: dx, dy: dy))
    }

    func draw(color: NSColor? = nil) {
        for line in lines {
            let text: NSAttributedString
            if let color {
                let recolored = NSMutableAttributedString(attributedString: line.text)
                recolored.addAttribute(.foregroundColor, value: color, range: NSRange(location: 0, length: recolored.length))
                text = recolored
            } else {
                text = line.text
            }
            text.draw(in: line.frame)
        }
    }
}
