import AppIntents

/// "Ask Pendant…": a question in, the pendant's answer back (same memory and tools).
struct AskPendantIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Pendant"
    static let description = IntentDescription("Asks your pendant a question and returns its answer.")

    @Parameter(title: "Question", requestValueDialog: "What do you want to ask?")
    var question: String

    static var parameterSummary: some ParameterSummary {
        Summary("Ask Pendant \(\.$question)")
    }

    func perform() async throws -> some ReturnsValue<String> & ProvidesDialog {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw $question.needsValueError("What do you want to ask?") }
        let answer = try await IntentAPI.run { try await $0.chat(text) }
        return .result(value: answer, dialog: "\(answer)")
    }
}
