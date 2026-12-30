import AppIntents

/// Opens Today and starts listening (hands-free: it sends when you stop talking).
/// For the Action Button, Siri and Control Center.
struct TalkToPendantIntent: AppIntent {
    static let title: LocalizedStringResource = "Talk to Pendant"
    static let description = IntentDescription("Opens Pendant and starts listening. It sends when you stop talking.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        // Also built into the widget extension (for the Control Center button); an intent that
        // opens the app runs in the app, so only the app needs to do anything here.
        #if !WIDGET_EXTENSION
        AppModel.current?.selectedTab = .today
        AppModel.current?.talkRequested = true
        #endif
        return .result()
    }
}
