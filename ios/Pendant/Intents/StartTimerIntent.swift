import AppIntents
import Foundation
import WidgetKit

/// "Start a Pendant timer": rings on the pendant (and pushes to the phone) when it's done.
struct StartTimerIntent: AppIntent {
    static let title: LocalizedStringResource = "Start a Pendant Timer"
    static let description = IntentDescription("Starts a timer on your pendant.")

    @Parameter(title: "Duration", requestValueDialog: "For how long?")
    var duration: Measurement<UnitDuration>

    @Parameter(title: "Label", default: "")
    var label: String

    init() {}

    /// For the widget's quick timer buttons.
    init(minutes: Int, label: String = "") {
        duration = Measurement(value: Double(minutes), unit: .minutes)
        self.label = label
    }

    static var parameterSummary: some ParameterSummary {
        Summary("Start a \(\.$duration) Pendant timer") { \.$label }
    }

    func perform() async throws -> some ProvidesDialog {
        let seconds = Int(duration.converted(to: .seconds).value.rounded())
        guard seconds >= 1, seconds <= 24 * 3600 else {
            throw PendantIntentError(message: "Timers can run from one second to 24 hours.")
        }
        let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try await IntentAPI.run { try await $0.addTimer(seconds: seconds, label: name) }
        WidgetCenter.shared.reloadAllTimelines()   // show the new countdown
        let length = Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
        return .result(dialog: name.isEmpty ? "Timer set for \(length)." : "\(name) timer set for \(length).")
    }
}
