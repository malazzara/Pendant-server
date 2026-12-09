import SwiftUI
import WidgetKit

/// Lock screen and home screen: the pendant's battery and the next timer.
struct PendantStatusWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "PendantStatus", provider: StatusProvider()) { entry in
            StatusWidgetView(entry: entry)
                .containerBackground(for: .widget) { Color.black }
        }
        .configurationDisplayName("Pendant")
        .description("Your pendant's battery and the next timer. The wide one adds quick timer buttons.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline, .systemSmall, .systemMedium])
    }
}

struct StatusWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: StatusEntry

    var body: some View {
        switch family {
        case .accessoryCircular: circular
        case .accessoryRectangular: rectangular
        case .accessoryInline: inline
        case .systemMedium: medium.environment(\.colorScheme, .dark)
        default: small.environment(\.colorScheme, .dark)   // always on black, like the app
        }
    }

    private var batteryText: String {
        guard let b = entry.battery else { return "--" }
        return "\(b)%"
    }

    private var batteryIcon: String {
        if entry.charging { return "battery.100percent.bolt" }
        switch entry.battery ?? 0 {
        case 75...: return "battery.100percent"
        case 50..<75: return "battery.75percent"
        case 25..<50: return "battery.50percent"
        case 10..<25: return "battery.25percent"
        default: return "battery.0percent"
        }
    }

    // MARK: lock screen

    @ViewBuilder private var circular: some View {
        if let next = entry.next {
            // A running timer matters more than the battery.
            VStack(spacing: 0) {
                Image(systemName: "timer").font(.caption2)
                Text(timerInterval: entry.date...max(entry.date, next.end), countsDown: true)
                    .font(.system(.caption, design: .rounded).monospacedDigit())
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.6)
            }
            .widgetAccentable()
        } else {
            Gauge(value: Double(entry.battery ?? 0), in: 0...100) {
                Image(systemName: entry.charging ? "bolt.fill" : "circle.fill")
            } currentValueLabel: {
                Text(entry.battery.map(String.init) ?? "--")
            }
            .gaugeStyle(.accessoryCircular)
            .widgetAccentable()
        }
    }

    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                Text("Pendant").font(.headline).widgetAccentable()
                Image(systemName: batteryIcon)
                Text(batteryText).monospacedDigit()
            }
            if !entry.paired {
                Text("Open the app to pair").foregroundStyle(.secondary)
            } else if let next = entry.next {
                HStack(spacing: 4) {
                    Image(systemName: "timer")
                    Text(next.label).lineLimit(1)
                    Text(next.end, style: .timer).monospacedDigit()
                }
            } else {
                Text(entry.online ? "No timers" : "Offline").foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var inline: some View {
        if let next = entry.next {
            Text("\(Image(systemName: "timer")) \(next.label) \(next.end, style: .timer)")
        } else {
            Text("\(Image(systemName: batteryIcon)) Pendant \(batteryText)")
        }
    }

    // MARK: home screen

    /// The small widget's status, plus buttons: talk, and timers that start without opening the app.
    private var medium: some View {
        HStack(spacing: 14) {
            small
            if entry.paired {
                Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                    GridRow {
                        Button(intent: TalkToPendantIntent()) {
                            Image(systemName: "mic.fill").font(.title3)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        .tint(Color.pAccent)
                        timerButton(5)
                    }
                    GridRow {
                        timerButton(10)
                        timerButton(20)
                    }
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.roundedRectangle(radius: 14))
                .frame(width: 150)
            }
        }
    }

    private func timerButton(_ minutes: Int) -> some View {
        Button(intent: StartTimerIntent(minutes: minutes)) {
            VStack(spacing: 0) {
                Text("\(minutes)").font(.system(.title3, design: .rounded).weight(.semibold))
                Text("min").font(.caption2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .tint(Color.pCard)
        .foregroundStyle(Color.pText)
        .accessibilityLabel("Start a \(minutes)-minute timer")
    }

    private var small: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                OrbView(state: .idle, size: 34)
                    .opacity(entry.online ? 1 : 0.45)
                Spacer()
                if entry.unread > 0 {
                    Text("\(entry.unread)")
                        .font(.caption.bold())
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Capsule().fill(Color.pAccent))
                        .foregroundStyle(.white)
                }
            }
            Spacer(minLength: 0)
            if !entry.paired {
                Text("Open Pendant to pair").font(.footnote).foregroundStyle(Color.pText)
            } else {
                HStack(spacing: 4) {
                    Image(systemName: batteryIcon)
                    Text(batteryText).monospacedDigit()
                    if !entry.online { Text("· offline").foregroundStyle(Color.pSecondary) }
                }
                .font(.footnote)
                .foregroundStyle(Color.pText)
                if let next = entry.next {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(next.label).font(.caption).foregroundStyle(Color.pSecondary).lineLimit(1)
                        Text(next.end, style: .timer)
                            .font(.system(.title2, design: .rounded).weight(.semibold).monospacedDigit())
                            .foregroundStyle(Color.pText)
                    }
                } else {
                    Text("No timers").font(.caption).foregroundStyle(Color.pSecondary)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

#Preview(as: .systemSmall) {
    PendantStatusWidget()
} timeline: {
    StatusEntry.sample
    StatusEntry(date: .now, paired: true, battery: 31, online: false)
}

#Preview(as: .systemMedium) {
    PendantStatusWidget()
} timeline: {
    StatusEntry.sample
}

#Preview(as: .accessoryRectangular) {
    PendantStatusWidget()
} timeline: {
    StatusEntry.sample
}
