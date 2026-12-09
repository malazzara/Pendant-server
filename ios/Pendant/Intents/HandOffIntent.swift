import AppIntents

/// "Hand off to Pendant…": a longer task that runs on the server; the answer lands in the inbox.
struct HandOffIntent: AppIntent {
    static let title: LocalizedStringResource = "Hand Off to Pendant"
    static let description = IntentDescription("Gives your pendant a longer task. It works on it in the background and the result shows up in the app's inbox.")

    @Parameter(title: "Task", requestValueDialog: "What should Pendant work on?")
    var task: String

    static var parameterSummary: some ParameterSummary {
        Summary("Hand off \(\.$task) to Pendant")
    }

    func perform() async throws -> some ReturnsValue<String> & ProvidesDialog {
        let text = task.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw $task.needsValueError("What should Pendant work on?") }
        let title = Self.title(for: text)
        let reply = try await IntentAPI.run { try await $0.handoff(task: text, title: title) }
        return .result(value: reply, dialog: "\(reply)")
    }

    /// The first few words, like the Ask screen's hand-off sheet suggests.
    static func title(for text: String) -> String {
        let words = text.split(whereSeparator: \.isWhitespace).prefix(4).joined(separator: " ")
        let trimmed = words.trimmingCharacters(in: .punctuationCharacters)
        return trimmed.isEmpty ? "Your task" : trimmed.prefix(1).uppercased() + trimmed.dropFirst()
    }
}
