import SwiftUI

/// One timer (live countdown) or reminder (date and time). Shared with the Timers tab.
struct AlarmRow: View {
    let alarm: Alarm

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: alarm.isTimer ? "timer" : "bell.fill")
                .font(.title3)
                .foregroundStyle(alarm.isTimer ? Color.pAmber : Color.pLink)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(alarm.label).font(.body).foregroundStyle(Color.pText).lineLimit(2)
                if !alarm.isTimer {
                    Text(Format.when(alarm.date)).font(.subheadline).foregroundStyle(Color.pSecondary)
                }
            }
            Spacer()
            if alarm.isTimer {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    if alarm.date > ctx.date {
                        Text(timerInterval: ctx.date...alarm.date, countsDown: true)
                            .font(.system(.title3, design: .rounded, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(Color.pText)
                    } else {
                        Text("Ringing").font(.headline).foregroundStyle(Color.pAmber)
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
