import SwiftUI

/// The next 12 hours around the orb: reminders as blue beads, timers as amber arcs (one turn is
/// an hour), and a white pointer on whatever is showing at the top. Drag around it to look ahead.
struct DayRing: View {
    let alarms: [Alarm]
    let focus: DayFocus
    let now: Date
    let side: CGFloat
    /// The angle under the finger, and whether the finger just came up.
    let onDrag: (Double) -> Void
    /// VoiceOver: 1 for the next item, -1 for the one before.
    let onStep: (Int) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Keeps counting past 360, so the pointer always takes the short way round.
    @State private var pointer: Double?

    private var u: CGFloat { side / Ring.units }

    var body: some View {
        let items = Day.items(alarms, now: now)
        ZStack {
            // Ticks turn with the clock, so the long ones are real hours.
            RingTicks(step: 5, start: firstHour, end: firstHour + 360, inner: 166, outer: 173)
                .stroke(Color.pTick, style: StrokeStyle(lineWidth: 1.5 * u, lineCap: .round))
            RingTicks(step: 30, start: firstHour, end: firstHour + 360, inner: 163, outer: 175)
                .stroke(Color.pSecondary, style: StrokeStyle(lineWidth: 2 * u, lineCap: .round))
            labels
            timers(items.filter(\.isTimer))
            beads(items.filter { !$0.isTimer })
            Capsule().fill(Color.pText)
                .frame(width: 5 * u, height: 29 * u)
                .offset(y: -166 * u)
                .rotationEffect(.degrees(pointer ?? focus.degrees))
        }
        .frame(width: side, height: side)
        .contentShape(.interaction, RingBand(inner: 84, outer: 192), eoFill: true)
        .gesture(DragGesture(minimumDistance: 0).onChanged { onDrag(Ring.degrees(at: $0.location, side: side)) })
        .onChange(of: focus.degrees) { old, new in
            let from = pointer ?? old
            withAnimation(reduceMotion ? nil : .spring(duration: 0.32, bounce: 0.25)) {
                pointer = from + Ring.turn(from: from, to: new)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Next 12 hours")
        .accessibilityValue(focus.spoken)
        .accessibilityHint(items.count > 1 ? "Swipe up or down to move through your timers and reminders." : "")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onStep(1)
            case .decrement: onStep(-1)
            @unknown default: break
            }
        }
    }

    /// Where the next full hour is.
    private var firstHour: Double {
        let next = Calendar.current.dateInterval(of: .hour, for: now)?.end ?? now
        return Day.degrees(to: next, now: now)
    }

    private var labels: some View {
        ZStack {
            Text("Now").position(place(0))
            // The full hours nearest a quarter, a half and three quarters of the way round.
            ForEach([2, 5, 8], id: \.self) { hour in
                let at = firstHour + Double(hour) * 30
                Text(Day.date(at: at, now: now).addingTimeInterval(1), format: .dateTime.hour())
                    .position(place(at))
            }
        }
        .font(.system(size: 13 * max(1, u)))
        .foregroundStyle(Color.pTertiary)
    }

    private func place(_ degrees: Double) -> CGPoint {
        Ring.point(radius: 143, degrees: degrees, in: CGRect(x: 0, y: 0, width: side, height: side))
    }

    private func timers(_ list: [Alarm]) -> some View {
        ForEach(Array(list.prefix(3).enumerated()), id: \.element.id) { i, alarm in
            let radius = 120 - CGFloat(i) * 10
            let line = StrokeStyle(lineWidth: 5 * u, lineCap: .round)
            RingArc(radius: radius, degrees: 360).stroke(Color.pCard, style: line)
            RingArc(radius: radius, degrees: alarm.date.timeIntervalSince(now) / 10)
                .stroke(i == 0 ? Color.pAmber : Color.pAmberDeep, style: line)
        }
    }

    private func beads(_ list: [Alarm]) -> some View {
        ForEach(list) { alarm in
            let on = alarm.id == focus.itemID
            Circle().fill(Color.pLink)
                .frame(width: 21 * u, height: 21 * u)
                .scaleEffect(on ? 1 : 0.71)
                .animation(.spring(duration: 0.3, bounce: 0.4), value: on)
                .offset(y: -169 * u)
                .rotationEffect(.degrees(Day.degrees(to: alarm.date, now: now)))
                .transition(.scale.combined(with: .opacity))
        }
    }
}
