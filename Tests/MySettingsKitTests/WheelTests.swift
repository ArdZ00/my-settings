import CoreGraphics
@testable import MySettingsKit
import XCTest

final class WheelTests: XCTestCase {
    private let bounds = CGRect(x: 0, y: 0, width: 320, height: 320)

    private func point(_ ring: WheelRing, radius: CGFloat, clockwiseFromTop degrees: CGFloat) -> CGPoint {
        let angle = (90 - degrees) * .pi / 180
        return CGPoint(x: ring.center.x + radius * cos(angle), y: ring.center.y + radius * sin(angle))
    }

    func testSegmentsAreClockwiseFromTop() {
        for count in [2, 3, 4, 5, 8, 12] {
            let ring = WheelRing(bounds: bounds, count: count)
            let middle = (ring.innerRadius + ring.outerRadius) / 2
            for index in 0..<count {
                let p = point(ring, radius: middle, clockwiseFromTop: CGFloat(index) * 360 / CGFloat(count))
                XCTAssertEqual(ring.segment(at: p), index, "\(count) dilim, \(index)")
            }
        }
    }

    func testCenterOutsideAndGapsHitNothing() {
        let ring = WheelRing(bounds: bounds, count: 6)
        XCTAssertNil(ring.segment(at: ring.center))
        XCTAssertNil(ring.segment(at: CGPoint(x: 2, y: 2)))
        XCTAssertNil(ring.segment(at: point(ring, radius: ring.outerRadius + 2, clockwiseFromTop: 0)))
        // İki dilimin tam sınırı (30°) boşluğa düşer.
        XCTAssertNil(ring.segment(at: point(ring, radius: ring.innerRadius + 4, clockwiseFromTop: 30)))
        XCTAssertNil(WheelRing(bounds: bounds, count: 0).segment(at: ring.center))
    }

    func testHitTestMatchesDrawnPath() {
        // İsabet testi ile çizilen şekil, köşeler dışında aynı alanı kapsamalı.
        for count in [3, 5, 8] {
            let ring = WheelRing(bounds: bounds, count: count)
            var mismatches = 0, inside = 0
            for x in stride(from: CGFloat(0), to: 320, by: 4) {
                for y in stride(from: CGFloat(0), to: 320, by: 4) {
                    let p = CGPoint(x: x, y: y)
                    guard let hit = ring.segment(at: p) else { continue }
                    inside += 1
                    if !ring.segmentPath(hit).contains(p) { mismatches += 1 }
                }
            }
            XCTAssertGreaterThan(inside, 1000)
            XCTAssertLessThan(Double(mismatches) / Double(inside), 0.03, "\(count) dilim")
        }
    }

    func testFitsRejectsRectsCrossingEdges() {
        let ring = WheelRing(bounds: bounds, count: 8)
        let center = ring.labelCenters(0)[0]
        XCTAssertTrue(ring.fits(CGRect(x: center.x - 15, y: center.y - 6, width: 30, height: 12), in: 0, padding: 2))
        XCTAssertFalse(ring.fits(CGRect(x: center.x - 80, y: center.y - 6, width: 160, height: 12), in: 0, padding: 2))
        XCTAssertFalse(ring.fits(CGRect(x: center.x - 15, y: center.y - 6, width: 30, height: 12), in: 1, padding: 2))
    }

    func testSegmentPathsStayInsideRing() {
        let ring = WheelRing(bounds: bounds, count: 5)
        for index in 0..<5 {
            let box = ring.segmentPath(index).boundingBoxOfPath
            XCTAssertTrue(bounds.insetBy(dx: 15, dy: 15).contains(box), "\(box)")
        }
    }

    // MARK: Sürükleme algılama

    func testDragDetectedOnlyWhenPasteboardChangesDuringPress() {
        var d = DragStartDetector()
        XCTAssertFalse(d.isNewDrag(buttonDown: false, changeCount: 10, now: 0))
        XCTAssertFalse(d.isNewDrag(buttonDown: true, changeCount: 10, now: 1))   // tıklama, sürükleme yok
        XCTAssertTrue(d.isNewDrag(buttonDown: true, changeCount: 11, now: 1.1))  // sürükleme başladı
        XCTAssertFalse(d.isNewDrag(buttonDown: false, changeCount: 11, now: 2))  // bırakıldı
        XCTAssertFalse(d.isNewDrag(buttonDown: true, changeCount: 11, now: 3))   // sonraki tıklama eski sürükleme değil
    }

    func testBrowserWritingJustBeforePressStillCounts() {
        var d = DragStartDetector()
        XCTAssertFalse(d.isNewDrag(buttonDown: false, changeCount: 5, now: 0))
        XCTAssertFalse(d.isNewDrag(buttonDown: false, changeCount: 6, now: 1.00)) // pano basıştan önce yazıldı
        XCTAssertTrue(d.isNewDrag(buttonDown: true, changeCount: 6, now: 1.05))
    }

    func testOldPasteboardChangeIsNotADrag() {
        var d = DragStartDetector()
        XCTAssertFalse(d.isNewDrag(buttonDown: false, changeCount: 5, now: 0))
        XCTAssertFalse(d.isNewDrag(buttonDown: false, changeCount: 6, now: 1.0))
        XCTAssertFalse(d.isNewDrag(buttonDown: false, changeCount: 6, now: 1.5))  // 0,2 sn'den uzun sabit
        XCTAssertFalse(d.isNewDrag(buttonDown: true, changeCount: 6, now: 2.0))
    }
}
