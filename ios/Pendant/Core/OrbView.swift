import SwiftUI

/// What the pendant is doing; each state has its own orb color.
enum OrbState: Sendable {
    case idle, listening, thinking, speaking

    var core: Color {
        switch self {
        case .idle: Color(hex: 0x7FF5E6)
        case .listening: Color(hex: 0xFFB3A1)
        case .thinking: Color(hex: 0xFFE0A0)
        case .speaking: Color(hex: 0xA9C8FF)
        }
    }

    var body: Color {
        switch self {
        case .idle: Color(hex: 0x1FB8B0)
        case .listening: Color(hex: 0xFF6F5E)
        case .thinking: Color.pAmber
        case .speaking: Color(hex: 0x3D7BFF)
        }
    }
}

/// The brand mark: a soft glowing orb that slowly "breathes". Drawn, not an image.
struct OrbView: View {
    var state: OrbState = .idle
    var size: CGFloat = 160
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle()
                .fill(state.body.opacity(0.45))
                .frame(width: size * 1.25, height: size * 1.25)
                .blur(radius: size * 0.28)
            Circle()
                .fill(RadialGradient(colors: [state.core, state.body, state.body.opacity(0.15)],
                                     center: .center, startRadius: 0, endRadius: size * 0.5))
                .frame(width: size, height: size)
                .blur(radius: size * 0.04)
        }
        .frame(width: size * 1.5, height: size * 1.5)
        .phaseAnimator([false, true]) { view, expanded in
            view.scaleEffect(reduceMotion ? 1 : (expanded ? 1.05 : 0.94))
                .opacity(expanded ? 1 : 0.85)
        } animation: { _ in
            .easeInOut(duration: state == .thinking ? 1.2 : 3)
        }
        .animation(.easeInOut(duration: 0.6), value: state)
        .accessibilityHidden(true)
    }
}

#Preview {
    VStack(spacing: 0) {
        OrbView(state: .idle, size: 120)
        HStack { OrbView(state: .listening, size: 50); OrbView(state: .thinking, size: 50); OrbView(state: .speaking, size: 50) }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .pendantBackground()
}
