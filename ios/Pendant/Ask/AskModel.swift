import Foundation

struct ChatMessage: Identifiable, Hashable, Sendable {
    enum Role: Sendable { case me, assistant, system }
    let id = UUID()
    let role: Role
    let text: String
}

@MainActor
@Observable
final class AskModel {
    var draft = ""
    private(set) var messages: [ChatMessage] = []
    private(set) var isWaiting = false

    var canSend: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isWaiting }

    /// 2–4 words from the text, for the hand-off title.
    var suggestedTitle: String {
        let words = draft.split(whereSeparator: \.isWhitespace).prefix(4)
        return words.joined(separator: " ").trimmingCharacters(in: .punctuationCharacters).capitalizedFirst
    }

    init(messages: [ChatMessage] = []) { self.messages = messages }

    func send(app: AppModel) async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft = ""
        messages.append(ChatMessage(role: .me, text: text))
        isWaiting = true
        defer { isWaiting = false }
        do {
            let answer = try await app.api.chat(text)
            messages.append(ChatMessage(role: .assistant, text: answer))
        } catch {
            if let msg = app.message(for: error) { messages.append(ChatMessage(role: .system, text: msg)) }
        }
    }

    func handOff(title: String, app: AppModel) async {
        let task = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !task.isEmpty else { return }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = ""
        messages.append(ChatMessage(role: .me, text: task))
        isWaiting = true
        defer { isWaiting = false }
        do {
            let reply = try await app.api.handoff(task: task, title: name.isEmpty ? "Your task" : name)
            messages.append(ChatMessage(role: .system, text: reply))
        } catch {
            if let msg = app.message(for: error) { messages.append(ChatMessage(role: .system, text: msg)) }
        }
    }

    func clear() { messages.removeAll() }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
