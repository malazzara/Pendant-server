import SwiftUI

/// The next few timers and reminders, with live countdowns for timers.
struct UpNextCard: View {
    let alarms: [Alarm]
    var onShowAll: () -> Void = {}

    var body: some View {
        Card(title: "Up next") {
            VStack(spacing: 0) {
                ForEach(Array(alarms.prefix(3).enumerated()), id: \.element.id) { i, alarm in
                    if i > 0 { Divider().overlay(Color.pHairline) }
                    AlarmRow(alarm: alarm).padding(.vertical, 8)
                }
                if alarms.count > 3 {
                    Button("All \(alarms.count) timers and reminders", action: onShowAll)
                        .font(.subheadline).foregroundStyle(Color.pLink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 8)
                }
            }
        }
    }
}

#Preview {
    let now = Date.now.timeIntervalSince1970
    UpNextCard(alarms: [Alarm(id: "1", at: now + 550, label: "Pizza", kind: "timer"),
                        Alarm(id: "2", at: now + 7200, label: "Call supplier", kind: "reminder")])
        .padding().pendantBackground().preferredColorScheme(.dark)
}
