import Foundation

/// A fact being edited. The id keeps rows stable while editing and reordering.
struct EditableFact: Identifiable, Hashable, Sendable {
    let id = UUID()
    var text: String
}

@MainActor
@Observable
final class MemoryModel {
    var facts: [EditableFact] = []
    private var savedFacts: [String] = []
    private(set) var notes: [Note] = []
    private(set) var history: [Exchange] = []
    private(set) var saving = false
    var error: String?

    var isDirty: Bool { cleaned != savedFacts }
    private var cleaned: [String] {
        facts.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// Notes grouped by topic, keeping the server's order (newest files first).
    var noteGroups: [(topic: String, items: [String])] {
        var order: [String] = []
        var groups: [String: [String]] = [:]
        for n in notes {
            if groups[n.meta] == nil { order.append(n.meta) }
            groups[n.meta, default: []].append(n.text)
        }
        return order.map { ($0, groups[$0] ?? []) }
    }

    func load(app: AppModel) async {
        let api = app.api
        do {
            async let f = api.memory()
            async let n = api.notes()
            async let h = api.history(limit: 100)
            let (facts, notes, history) = try await (f, n, h)
            if !isDirty { setFacts(facts) }
            self.notes = notes
            self.history = history
            error = nil
        } catch {
            self.error = app.message(for: error)
        }
    }

    func addFact() { facts.append(EditableFact(text: "")) }
    func delete(at offsets: IndexSet) { facts.remove(atOffsets: offsets) }
    func move(from source: IndexSet, to dest: Int) { facts.move(fromOffsets: source, toOffset: dest) }
    func revert() { setFacts(savedFacts) }

    func save(app: AppModel) async -> Bool {
        saving = true
        defer { saving = false }
        do {
            setFacts(try await app.api.saveMemory(cleaned))
            error = nil
            return true
        } catch {
            self.error = app.message(for: error)
            return false
        }
    }

    private func setFacts(_ list: [String]) {
        savedFacts = list
        facts = list.map { EditableFact(text: $0) }
    }

    func filteredHistory(_ query: String) -> [Exchange] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return history }
        return history.filter { $0.q.localizedCaseInsensitiveContains(q) || $0.a.localizedCaseInsensitiveContains(q) }
    }
}
