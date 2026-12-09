import AppIntents
import SwiftUI
import WidgetKit

/// Control Center (and lock screen / Action Button control): start talking to Pendant.
struct TalkControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.lazzara.pendant.talk") {
            ControlWidgetButton(action: TalkToPendantIntent()) {
                Label("Talk to Pendant", systemImage: "waveform.circle.fill")
            }
        }
        .displayName("Talk to Pendant")
        .description("Opens Pendant and starts listening.")
    }
}

/// Control Center: a 10-minute timer on the pendant, without opening anything.
struct TimerControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.lazzara.pendant.timer10") {
            ControlWidgetButton(action: StartTimerIntent(minutes: 10)) {
                Label("10-min Timer", systemImage: "timer")
            }
        }
        .displayName("Pendant 10-min Timer")
        .description("Starts a 10-minute timer on your pendant.")
    }
}
