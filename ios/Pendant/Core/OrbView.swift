import SwiftUI

/// What the pendant is doing; each state has its own orb color.
enum OrbState: Sendable {
    case idle, listening, thinking, speaking

    /// Gradient stops from the lit highlight to the dark rim, as on the pendant
    /// (Claude Design canvas "Pendant UI", Device artboard).
    var stops: [Gradient.Stop] {
        let (hi, mid, deep, rim, midAt, deepAt): (UInt32, UInt32, UInt32, UInt32, CGFloat, CGFloat) = switch self {
        case .idle: (0xD8FFF8, 0x39D9C8, 0x0C6B6C, 0x03292A, 0.32, 0.72)
        case .listening: (0xFFE1DA, 0xFF6A58, 0xA3221A, 0x3A0906, 0.34, 0.74)
        case .thinking: (0xFFF2D6, 0xFFBB3D, 0x9A5A07, 0x301B01, 0.34, 0.74)
        case .speaking: (0xE1ECFF, 0x5C97FF, 0x163F9C, 0x051333, 0.34, 0.74)
        }
        return [.init(color: Color(hex: hi), location: 0),
                .init(color: Color(hex: mid), location: midAt),
                .init(color: Color(hex: deep), location: deepAt),
                .init(color: Color(hex: rim), location: 1)]
    }

    /// The soft light around the sphere.
    var glow: Color {
        switch self {
        case .idle: Color(hex: 0x39D9C8, opacity: 0.38)
        case .listening: Color(hex: 0xFF6252, opacity: 0.42)
        case .thinking: Color(hex: 0xFFBB3D, opacity: 0.40)
        case .speaking: Color(hex: 0x5C97FF, opacity: 0.40)
        }
    }

    /// Breathing range and speed, matching the pendant's animations.
    var motion: (low: CGFloat, high: CGFloat, seconds: Double) {
        switch self {
        case .idle: (1, 1.06, 2)
        case .listening: (0.9, 1.08, 0.45)
        case .thinking: (0.9, 1.08, 0.7)
        case .speaking: (0.96, 1.1, 0.35)
        }
    }
}

/// The brand mark: a glowing sphere lit from the upper left that slowly breathes.
/// Drawn, not an image.
struct OrbView: View {
    var state: OrbState = .idle
    var size: CGFloat = 160
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .fill(RadialGradient(stops: state.stops,
                                 center: UnitPoint(x: 0.35, y: 0.30),
                                 startRadius: 0,
                                 endRadius: size * 0.955))  // CSS "farthest-corner" from (35%, 30%)
            .frame(width: size, height: size)
            .shadow(color: state.glow, radius: size * 0.3)
            .shadow(color: state.glow.opacity(0.5), radius: size * 0.12)
            .frame(width: size * 1.5, height: size * 1.5)
            .phaseAnimator([false, true]) { view, expanded in
                let m = state.motion
                return view.scaleEffect(reduceMotion ? 1 : (expanded ? m.high : m.low))
            } animation: { _ in
                .easeInOut(duration: state.motion.seconds)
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
