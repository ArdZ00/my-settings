import Foundation

/// Fare basılıyken sürükleme panosunda yeni bir sürükleme başladı mı?
///
/// Sürükleme panosunun `changeCount` değeri her sürüklemede artar. Düğme bırakılıyken
/// görülen değer "dinlenme" değeridir; düğme basılıyken farklı bir değer görülürse yeni
/// bir sürükleme vardır. Bazı tarayıcılar panoyu düğme basışı algılanmadan hemen önce
/// yazar; bu yüzden düğme bırakılıyken değişen değer, 0,2 sn sabit kalmadan dinlenme
/// değeri sayılmaz. Bir sürükleme bittiğinde ise (düğme bırakıldı) hemen kabul edilir.
public struct DragStartDetector: Sendable {
    private var resting: Int?
    private var lastSeen: Int?
    private var lastChange: TimeInterval = -.infinity
    private var buttonWasDown = false
    public static let settleTime: TimeInterval = 0.2

    public init() {}

    public mutating func isNewDrag(buttonDown: Bool, changeCount: Int, now: TimeInterval) -> Bool {
        if lastSeen != changeCount {
            if lastSeen != nil { lastChange = now }
            lastSeen = changeCount
        }
        if resting == nil { resting = changeCount }
        defer { buttonWasDown = buttonDown }
        guard buttonDown else {
            if buttonWasDown || now - lastChange > Self.settleTime { resting = changeCount }
            return false
        }
        return changeCount != resting
    }
}
