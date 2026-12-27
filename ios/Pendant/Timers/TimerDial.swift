import SwiftUI

/// Sets a timer by turning the amber knob: one full turn is an hour.
struct TimerDial: View {
    @Binding var minutes: Int
    let side: CGFloat

    static let range = 1...60
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The finger's angle last time, and how far round it has gone. Counting the turn (rather
    /// than reading the angle) stops the knob at 1 and 60 instead of jumping across the top.
    @State private var last: Double?
    @State private var turned = 0.0

    private var u: CGFloat { side / Ring.units }

    var body: some View {
        ZStack {
            RingTicks(step: 6, inner: 162, outer: 174)
                .stroke(Color.pTick, style: StrokeStyle(lineWidth: 2 * u, lineCap: .round))
            RingTicks(step: 6, end: Double(minutes) * 6 + 0.1, inner: 162, outer: 174)
                .stroke(Color.pAmber, style: StrokeStyle(lineWidth: 2.6 * u, lineCap: .round))
            knob
            VStack(spacing: 0) {
                Text(minutes, format: .number)
                    .font(.system(size: 92 * u, weight: .light))
                    .monospacedDigit()
                    .kerning(-2)
                    .foregroundStyle(Color.pText)
                Text(minutes == 1 ? "minute" : "minutes").font(.body).foregroundStyle(Color.pSecondary)
            }
        }
        .frame(width: side, height: side)
        .contentShape(.interaction, RingBand(inner: 96, outer: 190), eoFill: true)
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { turn(to: Ring.degrees(at: $0.location, side: side)) }
            .onEnded { _ in last = nil })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Timer length")
        .accessibilityValue("\(minutes) \(minutes == 1 ? "minute" : "minutes")")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: set(minutes + 1)
            case .decrement: set(minutes - 1)
            @unknown default: break
            }
        }
    }

    private var knob: some View {
        ZStack {
            Circle().fill(Color.pAmber)
            Capsule().fill(Color(hex: 0x5C3A05)).frame(width: 2.4 * u, height: 14 * u)
        }
        .frame(width: 38 * u, height: 38 * u)
        .scaleEffect(last == nil ? 1 : 1.12)
        .offset(y: -140 * u)
        .rotationEffect(.degrees(Double(minutes) * 6))
        .animation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0.3), value: minutes)
        .animation(.spring(duration: 0.25), value: last == nil)
    }

    private func turn(to angle: Double) {
        if let last {
            turned += Ring.turn(from: last, to: angle)
        } else {
            turned = angle < 3 ? 360 : angle   // the top is a full hour
        }
        last = angle
        // Past either end the finger has to come back before the knob moves again.
        turned = min(372, max(-12, turned))
        set(Int((turned / 6).rounded()))
    }

    private func set(_ new: Int) {
        let clamped = min(Self.range.upperBound, max(Self.range.lowerBound, new))
        guard clamped != minutes else { return }
        minutes = clamped
        Haptics.step()
    }
}

#Preview {
    @Previewable @State var minutes = 15
    TimerDial(minutes: $minutes, side: 310).pendantBackground().preferredColorScheme(.dark)
}
