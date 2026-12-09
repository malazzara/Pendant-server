import AppIntents

/// Opens Ask, ready to hold the mic. Good on the Action Button.
struct TalkToPendantIntent: AppIntent {
    static let title: LocalizedStringResource = "Talk to Pendant"
    static let description = IntentDescription("Opens Pendant to the Ask screen.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppModel.current?.selectedTab = .ask
        return .result()
    }
}
