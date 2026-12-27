import Foundation

/// A fact being edited. The id keeps rows stable while editing and reordering.
struct EditableFact: Identifiable, Hashable, Sendable {
    let id = UUID()
    var text: String
}

/// A fact just removed, and where it was, for Undo.
struct ForgottenFact: Hashable, Sendable {
    let text: String
    let index: Int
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

    func load(app: AppModel) async {
        let api = app.api
        do {
            async let f = api.memory()
            async let n = api.notes()
            async let h = api.history(limit: 100)
            let (facts, notes, history) = try await (f, n, h)
            if !isDirty && !saving { setFacts(facts) }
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

    /// Removes one fact. Starts from the server's current list, since the pendant may have
    /// learned something since this one was loaded. Nil if it didn't work.
    func forget(_ text: String, app: AppModel) async -> ForgottenFact? {
        var index: Int?
        let ok = await change(app: app) { list in
            index = list.firstIndex(of: text)
            if let index { list.remove(at: index) }
        }
        return ok ? index.map { ForgottenFact(text: text, index: $0) } : nil
    }

    func restore(_ fact: ForgottenFact, app: AppModel) async -> Bool {
        await change(app: app) { list in
            if !list.contains(fact.text) { list.insert(fact.text, at: min(fact.index, list.count)) }
        }
    }

    private func change(app: AppModel, _ edit: (inout [String]) -> Void) async -> Bool {
        guard !saving else { return false }
        saving = true
        defer { saving = false }
        do {
            var list = try await app.api.memory()
            edit(&list)
            setFacts(try await app.api.saveMemory(list))
            error = nil
            return true
        } catch {
            self.error = app.message(for: error)
            return false
        }
    }

    private func setFacts(_ list: [String]) {
        savedFacts = list
        // Keep the ids of facts that are still here, so rows stay put.
        var old = facts
        facts = list.map { text in
            guard let i = old.firstIndex(where: { $0.text == text }) else { return EditableFact(text: text) }
            return old.remove(at: i)
        }
    }

    func filteredHistory(_ query: String) -> [Exchange] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return history }
        return history.filter { $0.q.localizedCaseInsensitiveContains(q) || $0.a.localizedCaseInsensitiveContains(q) }
    }
}
