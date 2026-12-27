import UIKit

@MainActor
enum Haptics {
    private static let selection = UISelectionFeedbackGenerator()
    private static let firm = UIImpactFeedbackGenerator(style: .rigid)
    private static let soft = UIImpactFeedbackGenerator(style: .soft)
    private static let light = UIImpactFeedbackGenerator(style: .light)

    static func tap() { light.impactOccurred() }
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    static func error() { UINotificationFeedbackGenerator().notificationOccurred(.error) }

    /// One minute or step on a ring.
    static func step() { selection.selectionChanged(); selection.prepare() }
    /// The ring landed on an item.
    static func land() { firm.impactOccurred(); firm.prepare() }
    /// The answer arrived.
    static func answer() { soft.impactOccurred() }
}
