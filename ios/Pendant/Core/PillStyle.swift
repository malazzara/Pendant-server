import SwiftUI

/// The rounded buttons on Today, Timers and Memory. `light` is for the one main action.
struct PillStyle: ButtonStyle {
    var light = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(light ? .semibold : .medium))
            .monospacedDigit()
            .lineLimit(1)
            .foregroundStyle(light ? Color.black : Color.pText)
            .padding(.horizontal, 20)
            .frame(minWidth: 48, minHeight: 48)
            .background(light ? Color.pText : Color.pCard, in: Capsule())
            .opacity(isEnabled ? 1 : 0.5)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.spring(duration: 0.2), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == PillStyle {
    static var pill: PillStyle { PillStyle() }
    static var lightPill: PillStyle { PillStyle(light: true) }
}
