import SwiftUI

/// One timer (a ring with what's left, on the dial's scale: a full ring is an hour) or reminder.
struct AlarmRow: View {
    let alarm: Alarm
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        TimelineView(.periodic(from: .now, by: alarm.isTimer ? 1 : 30)) { context in
            let now = context.date
            let ringing = alarm.date <= now
            let (clock, unit) = Day.clock(alarm.date)
            HStack(spacing: 14) {
                if alarm.isTimer {
                    MiniRing(degrees: alarm.date.timeIntervalSince(now) / 10, color: .pAmber)
                } else {
                    Circle().fill(Color.pLink).frame(width: 11, height: 11).frame(width: 30, height: 30)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(alarm.label).foregroundStyle(Color.pText).lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                    if !alarm.isTimer, !ringing, let day = Day.dayName(alarm.date, now: now) {
                        Text(day).font(.subheadline).foregroundStyle(Color.pTertiary)
                    }
                }
                Spacer(minLength: 8)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    if ringing {
                        Text("Ringing").font(.headline).foregroundStyle(Color.pAmber)
                    } else if alarm.isTimer {
                        Text(Day.countdown(to: alarm.date, now: now)).font(.title2.weight(.light))
                    } else {
                        Text(clock).font(.title2.weight(.light))
                        Text(unit).font(.footnote).foregroundStyle(Color.pTertiary)
                    }
                }
                .monospacedDigit()
                .foregroundStyle(Color.pText)
                .lineLimit(1)
                .fixedSize()
            }
            .frame(minHeight: 46)
        }
        .accessibilityElement(children: .combine)
    }
}
