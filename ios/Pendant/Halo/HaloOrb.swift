import SwiftUI

/// The orb on every screen: teal at rest, coral while it listens (swelling with your voice),
/// amber while it thinks, blue while it speaks. A new color floods out from `origin`.
/// Drawn at one size and scaled, so it can glide between the ring and the dock.
struct HaloOrb: View {
    static let size: CGFloat = 160

    var stage: TalkStage
    var origin: UnitPoint = .center
    /// Off in the dock, where the small orb sits still without a halo.
    var isLarge = true
    let level: () -> Float

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var layers: [Layer] = []

    private struct Layer: Identifiable {
        let id = UUID()
        let state: OrbState
        let origin: UnitPoint
    }

    var body: some View {
        TimelineView(.animation(paused: !stage.isBusy || reduceMotion)) { context in
            let scale = scale(at: context.date.timeIntervalSinceReferenceDate)
            sphere
                .phaseAnimator([false, true]) { view, up in
                    view.scaleEffect(up && stage == .off && isLarge && !reduceMotion ? 1.05 : 1)
                } animation: { _ in .easeInOut(duration: 2) }
                .scaleEffect(scale)
                .animation(.spring(duration: 0.16), value: scale)
        }
        .background { glow }
        .onChange(of: stage.orb, initial: true) { _, new in flood(to: new) }
        .accessibilityHidden(true)
    }

    private var sphere: some View {
        ZStack {
            ForEach(layers) { layer in
                Circle()
                    .fill(RadialGradient(stops: layer.state.stops, center: UnitPoint(x: 0.35, y: 0.30),
                                         startRadius: 0, endRadius: Self.size * 0.955))
                    .transition(.asymmetric(
                        insertion: reduceMotion
                            ? AnyTransition.opacity
                            : .modifier(active: Flood(origin: layer.origin, progress: 0),
                                        identity: Flood(origin: layer.origin, progress: 1)),
                        removal: .identity))
            }
        }
        .frame(width: Self.size, height: Self.size)
        .clipShape(Circle())
    }

    private var glow: some View {
        RadialGradient(colors: [stage.orb.glow.opacity(0.75), .clear], center: .center,
                       startRadius: Self.size * 0.43, endRadius: Self.size * 1.06)
            .frame(width: Self.size * 2.12, height: Self.size * 2.12)
            .opacity(isLarge ? 1 : 0)
            .animation(.easeInOut(duration: 0.45), value: stage)
            .animation(.easeInOut(duration: 0.3), value: isLarge)
            .allowsHitTesting(false)
    }

    private func flood(to state: OrbState) {
        guard layers.last?.state != state else { return }
        let layer = Layer(state: state, origin: state == .listening ? origin : .center)
        if layers.isEmpty { layers = [layer]; return }
        withAnimation(.smooth(duration: 0.5)) { layers.append(layer) }
        // Drop the covered colors once this one has filled the orb.
        Task {
            try? await Task.sleep(for: .seconds(0.8))
            guard let i = layers.firstIndex(where: { $0.id == layer.id }), i > 0 else { return }
            layers.removeFirst(i)
        }
    }

    private func scale(at t: TimeInterval) -> CGFloat {
        guard isLarge else { return 1 }
        switch stage {
        case .off: return 1
        case .listening: return reduceMotion ? 1.12 : 1.12 + 0.2 * CGFloat(min(1, level()))
        case .thinking, .done: return 1.05
        case .speaking: return reduceMotion ? 1.1 : 1.12 + 0.03 * sin(t * 5)
        }
    }
}

/// Uncovers a color as a circle growing from the thumb.
private struct Flood: ViewModifier {
    let origin: UnitPoint
    var progress: CGFloat

    func body(content: Content) -> some View {
        content.mask {
            Circle()
                .frame(width: HaloOrb.size * 3, height: HaloOrb.size * 3)
                .scaleEffect(max(0.001, progress))
                .blur(radius: 10)
                .position(x: HaloOrb.size * origin.x, y: HaloOrb.size * origin.y)
        }
    }
}

/// The amber spark that circles the orb while a background job runs.
struct JobSpark: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var turning = false

    var body: some View {
        GeometryReader { geo in
            let u = geo.size.width / Ring.units
            ZStack {
                RingArc(radius: 70, degrees: 71)
                    .stroke(Color.pAmber.opacity(0.35), style: StrokeStyle(lineWidth: 2.5 * u, lineCap: .round))
                    .rotationEffect(.degrees(-75))
                Circle().fill(Color.pAmber)
                    .frame(width: 9 * u, height: 9 * u)
                    .offset(y: -70 * u)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .rotationEffect(.degrees(turning ? 360 : 0))
            .animation(reduceMotion ? nil : .linear(duration: 3.4).repeatForever(autoreverses: false), value: turning)
        }
        .onAppear { if !reduceMotion { turning = true } }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

#Preview {
    VStack(spacing: 80) {
        HaloOrb(stage: .off) { 0 }
        HaloOrb(stage: .thinking) { 0 }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .pendantBackground().preferredColorScheme(.dark)
}
