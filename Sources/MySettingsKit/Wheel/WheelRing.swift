import CoreGraphics
import Foundation

/// Çarkın halka geometrisi: N eşit dilim, ilk dilim saat 12 yönünde, saat yönünde sıralı.
///
/// Dilimler arasındaki boşluk açısal değil, sabit genişliktedir (`gap` nokta); böylece iç
/// ve dış kenarda aynı kalınlıkta görünür. İsabet testi kutupsal koordinatla yapılır.
public struct WheelRing: Sendable {
    public let bounds: CGRect
    public let count: Int

    public init(bounds: CGRect, count: Int) {
        self.bounds = bounds
        self.count = max(0, count)
    }

    /// 320 noktalık tasarım boyutuna göre ölçek.
    public var unit: CGFloat { min(bounds.width, bounds.height) / 320 }
    public var center: CGPoint { CGPoint(x: bounds.midX, y: bounds.midY) }
    public var outerRadius: CGFloat { min(bounds.width, bounds.height) * 0.44 }
    public var innerRadius: CGFloat { outerRadius * 0.42 }
    /// Dilimler arası boşluk (nokta).
    public var gap: CGFloat { 3 * unit }
    /// Dilim köşelerinin yuvarlaklığı (nokta).
    public var cornerRadius: CGFloat { 9 * unit }

    /// Dilimin açısal genişliği (radyan).
    public var sweep: CGFloat { count > 0 ? 2 * .pi / CGFloat(count) : 0 }

    /// Dilimin orta açısı (radyan, matematiksel yön: 0 = sağ, saat yönünün tersi pozitif).
    public func midAngle(_ index: Int) -> CGFloat {
        .pi / 2 - CGFloat(index) * sweep
    }

    /// Noktanın üzerinde olduğu dilim; halka dışında ya da dilimler arası boşlukta nil.
    public func segment(at point: CGPoint) -> Int? {
        guard count > 0 else { return nil }
        let dx = point.x - center.x, dy = point.y - center.y
        let distance = hypot(dx, dy)
        guard distance >= innerRadius, distance <= outerRadius else { return nil }
        // Saat 12'den saat yönünde ölçülen açı, 0…2π.
        var clockwise = .pi / 2 - atan2(dy, dx)
        clockwise = clockwise.truncatingRemainder(dividingBy: 2 * .pi)
        if clockwise < 0 { clockwise += 2 * .pi }
        let index = Int(((clockwise + sweep / 2) / sweep).rounded(.down)) % count
        return contains(point, in: index, padding: 0) ? index : nil
    }

    /// Nokta, `index` dilimin içinde (kenarlardan en az `padding` uzakta) mı?
    public func contains(_ point: CGPoint, in index: Int, padding: CGFloat) -> Bool {
        guard count > 0 else { return false }
        let dx = point.x - center.x, dy = point.y - center.y
        let distance = hypot(dx, dy)
        guard distance >= innerRadius + padding, distance <= outerRadius - padding else { return false }
        if count == 1 { return true }
        // Dilim, merkezden geçen iki kenar doğrusu arasındaki kamadır. Noktanın her kenar
        // doğrusuna, dilimin içine doğru ölçülen dik uzaklığı en az gap/2 + padding olmalı.
        // (Kama açısı π'den küçük ya da eşit olduğundan iki yarım düzlemin kesişimi tam olarak kamadır.)
        let mid = midAngle(index)
        let a = mid + sweep / 2     // saat yönünün tersindeki kenar
        let b = mid - sweep / 2     // saat yönündeki kenar
        let insideA = dx * sin(a) - dy * cos(a)
        let insideB = dy * cos(b) - dx * sin(b)
        let margin = gap / 2 + padding
        return insideA >= margin && insideB >= margin
    }

    /// Dilimin yuvarlatılmış köşeli çizim yolu.
    public func segmentPath(_ index: Int) -> CGPath {
        let path = CGMutablePath()
        guard count > 0 else { return path }
        if count == 1 {
            path.addEllipse(in: CGRect(x: center.x - outerRadius, y: center.y - outerRadius,
                                       width: 2 * outerRadius, height: 2 * outerRadius))
            path.addEllipse(in: CGRect(x: center.x - innerRadius, y: center.y - innerRadius,
                                       width: 2 * innerRadius, height: 2 * innerRadius))
            return path
        }
        let mid = midAngle(index)
        let half = sweep / 2
        // Sabit genişlikli boşluk: kenar doğrusu, radyal doğrudan gap/2 kadar içeri kaydırılmıştır.
        // r yarıçaplı çember üzerinde bu, asin(gap/2 / r) kadar açısal içeri kayma demektir.
        func inset(_ r: CGFloat) -> CGFloat { asin(min(1, (gap / 2) / r)) }
        let outerStart = mid + half - inset(outerRadius), outerEnd = mid - half + inset(outerRadius)
        let innerStart = mid - half + inset(innerRadius), innerEnd = mid + half - inset(innerRadius)
        let k = min(cornerRadius, (outerRadius - innerRadius) / 3, innerRadius * (innerStart - innerEnd).magnitude / 3)
        func point(_ r: CGFloat, _ angle: CGFloat) -> CGPoint {
            CGPoint(x: center.x + r * cos(angle), y: center.y + r * sin(angle))
        }
        /// Köşeden kenar boyunca `k` uzaklıktaki nokta (iki köşe arasındaki doğru üzerinde).
        func along(_ from: CGPoint, toward: CGPoint) -> CGPoint {
            let length = hypot(toward.x - from.x, toward.y - from.y)
            let t = length > 0 ? k / length : 0
            return CGPoint(x: from.x + (toward.x - from.x) * t, y: from.y + (toward.y - from.y) * t)
        }
        let outerA = point(outerRadius, outerStart), outerB = point(outerRadius, outerEnd)
        let innerB = point(innerRadius, innerStart), innerA = point(innerRadius, innerEnd)
        let outerArcInset = k / outerRadius, innerArcInset = k / innerRadius

        // Dış yay (saat yönünde, a → b)
        path.move(to: along(outerA, toward: innerA))
        path.addQuadCurve(to: point(outerRadius, outerStart - outerArcInset), control: outerA)
        path.addArc(center: center, radius: outerRadius, startAngle: outerStart - outerArcInset,
                    endAngle: outerEnd + outerArcInset, clockwise: true)
        path.addQuadCurve(to: along(outerB, toward: innerB), control: outerB)
        // b kenarı (dışarıdan içe)
        path.addLine(to: along(innerB, toward: outerB))
        path.addQuadCurve(to: point(innerRadius, innerStart + innerArcInset), control: innerB)
        // İç yay (saat yönünün tersine, b → a)
        path.addArc(center: center, radius: innerRadius, startAngle: innerStart + innerArcInset,
                    endAngle: innerEnd - innerArcInset, clockwise: false)
        path.addQuadCurve(to: along(innerA, toward: outerA), control: innerA)
        path.closeSubpath()
        return path
    }

    /// Etiket bloğu için aday merkezler: önce dilimin halka ortası, sonra içe/dışa kaydırılmış konumlar.
    public func labelCenters(_ index: Int) -> [CGPoint] {
        let angle = midAngle(index)
        let middle = (innerRadius + outerRadius) / 2
        let steps: [CGFloat] = [0, 0.04, -0.04, 0.08, -0.08, 0.12, -0.12, 0.16]
        return steps.map { step in
            let r = middle + step * outerRadius
            return CGPoint(x: center.x + r * cos(angle), y: center.y + r * sin(angle))
        }
    }

    /// Dikdörtgenin tamamı (kenarları boyunca örneklenerek) dilimin içinde mi?
    /// İç çember dikdörtgenin kenarına yandan girebildiği için yalnızca köşeler yetmez.
    public func fits(_ rect: CGRect, in index: Int, padding: CGFloat) -> Bool {
        let samples = 6
        for step in 0...samples {
            let t = CGFloat(step) / CGFloat(samples)
            let points = [CGPoint(x: rect.minX + rect.width * t, y: rect.minY),
                          CGPoint(x: rect.minX + rect.width * t, y: rect.maxY),
                          CGPoint(x: rect.minX, y: rect.minY + rect.height * t),
                          CGPoint(x: rect.maxX, y: rect.minY + rect.height * t)]
            if !points.allSatisfy({ contains($0, in: index, padding: padding) }) { return false }
        }
        return true
    }
}
