import SwiftUI

/// The day ring's other face while you talk: 120 radial lines that follow your voice, chase
/// round like a comet while it thinks, and pulse softly while it speaks.
struct WaveRing: View {
    let stage: TalkStage
    let level: () -> Float

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var previous: TalkStage = .off
    @State private var changed = Date.distantPast
    /// Still easing into the last shape, so keep drawing for a moment after the talking stops.
    @State private var settling = false

    var body: some View {
        TimelineView(.animation(paused: !(stage.isBusy || settling) || reduceMotion)) { context in
            Canvas { canvas, size in
                let rect = CGRect(origin: .zero, size: size)
                let t = reduceMotion ? 1.2 : context.date.timeIntervalSinceReferenceDate
                let loud = Double(min(1, level()))
                // Ease from the last shape into this one instead of jumping.
                let mix = reduceMotion ? 1 : min(1, max(0, context.date.timeIntervalSince(changed) / 0.4))
                var path = Path()
                for i in 0..<120 {
                    let a = Double(i) * 3
                    var n = length(stage, a, t, loud)
                    if mix < 1 { n = n * mix + length(previous, a, t, loud) * (1 - mix) }
                    path.move(to: Ring.point(radius: 124, degrees: a, in: rect))
                    path.addLine(to: Ring.point(radius: 124 + n, degrees: a, in: rect))
                }
                canvas.stroke(path, with: .color(.white),
                              style: StrokeStyle(lineWidth: 3 * size.width / Ring.units, lineCap: .round))
            }
        }
        .colorMultiply(stage.orb.line)
        .animation(.easeInOut(duration: 0.5), value: stage)
        .onChange(of: stage) { old, _ in
            previous = old
            changed = .now
            settling = true
        }
        .task(id: changed) {
            try? await Task.sleep(for: .seconds(0.6))
            if !Task.isCancelled { settling = false }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func length(_ stage: TalkStage, _ a: Double, _ t: Double, _ loud: Double) -> Double {
        let r = a * .pi / 180
        switch stage {
        case .off, .done:
            return 2
        case .listening:
            if reduceMotion { return 12 }
            return 3 + 34 * loud * pow(abs(sin(r * 2.5 + t * 1.3) * cos(r * 4 - t * 2.1)), 0.8)
        case .thinking:
            // Brightest at the head, fading behind it.
            let behind = (t * 210 - a).truncatingRemainder(dividingBy: 360)
            return 3 + 22 * exp(-(behind < 0 ? behind + 360 : behind) / 46)
        case .speaking:
            if reduceMotion { return 8 }
            let breath = 0.45 + 0.3 * sin(t * 2.3) + 0.15 * sin(t * 3.7 + 1)
            return 5 + (6 + 12 * breath) * (0.5 + 0.5 * sin(r * 6 - t * 5))
        }
    }
}
