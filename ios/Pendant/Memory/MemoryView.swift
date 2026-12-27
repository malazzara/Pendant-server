import SwiftUI

/// What it knows about you, your notes and past exchanges, each on the wheel.
struct MemoryView: View {
    let model: MemoryModel
    @Environment(AppModel.self) private var app
    @State private var section: Section = .facts
    /// The fact you tapped, which shows Forget.
    @State private var open: String?
    @State private var forgotten: ForgottenFact?
    @State private var loaded = false

    enum Section: String, CaseIterable { case facts = "About you", notes = "Notes", history = "History" }

    var body: some View {
        VStack(spacing: 0) {
            tabs
            if let error = model.error {
                ErrorBanner(message: error) { Task { await model.load(app: app) } }.padding(.horizontal, 24)
            }
            Group {
                if items.isEmpty { empty } else { wheel }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottomTrailing) { actions }
        }
        .task {
            await model.load(app: app)
            loaded = true
        }
        .task(id: forgotten) {
            guard forgotten != nil else { return }
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { withAnimation { forgotten = nil } }
        }
    }

    private var items: [WheelItem] {
        switch section {
        case .facts: model.facts.map { WheelItem(id: $0.id.uuidString, text: $0.text) }
        case .notes: WheelItem.unique(model.notes.map { ("\($0.meta)|\($0.text)", $0.text, $0.meta, nil) })
        case .history: WheelItem.unique(model.history.map { ("\($0.t)", $0.q, "\(Format.ago($0.date)) · \($0.a)", 2) })
        }
    }

    // MARK: pieces

    private var tabs: some View {
        HStack(spacing: 20) {
            ForEach(Section.allCases, id: \.self) { s in
                Button(s.rawValue) {
                    guard s != section else { return }
                    Haptics.tap()
                    open = nil
                    section = s
                }
                .font(.title3.weight(.semibold))
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(s == section ? Color.pText : Color.pTertiary)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                .accessibilityAddTraits(s == section ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .buttonStyle(.plain)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)   // three words have to fit side by side
        .padding(EdgeInsets(top: 18, leading: 24, bottom: 6, trailing: 24))
    }

    private var wheel: some View {
        MemoryWheel(items: items, hint: section == .facts ? "Shows Forget." : section == .history ? "Opens the full answer." : "",
                    tap: tap) { item in
            if section == .facts, open == item.id {
                Button("Forget") { forget(item) }
                    .buttonStyle(.pill)
                    .fixedSize()
                    .transition(.opacity.combined(with: .scale(scale: 0.8, anchor: .trailing)))
            }
        }
        .id(section)   // each section starts at its own top
        .animation(.spring(duration: 0.3), value: open)
        .animation(.spring(duration: 0.35), value: model.facts)
    }

    @ViewBuilder private var empty: some View {
        if !loaded {
            ProgressView()
        } else if model.error == nil {
            switch section {
            case .facts:
                ContentUnavailableView("Nothing yet", systemImage: "person.text.rectangle",
                                       description: Text("Tell the pendant to remember something, or add it with Edit."))
            case .notes:
                ContentUnavailableView("No notes yet", systemImage: "note.text",
                                       description: Text("Ask the pendant to note something down."))
            case .history:
                ContentUnavailableView("No history yet", systemImage: "clock")
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 10) {
            if let forgotten {
                Button("Undo", systemImage: "arrow.uturn.backward") { undo(forgotten) }
                    .transition(.opacity)
            }
            switch section {
            case .facts: Button("Edit") { open = nil; app.sheet = .editFacts }
            case .history: Button("Search", systemImage: "magnifyingglass") { app.sheet = .searchHistory }
            case .notes: EmptyView()
            }
        }
        .buttonStyle(.pill)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(.trailing, 20)
        .padding(.bottom, 10)
    }

    // MARK: actions

    private func tap(_ item: WheelItem) {
        switch section {
        case .facts:
            Haptics.tap()
            open = open == item.id ? nil : item.id
        case .notes: break
        case .history:
            if let i = items.firstIndex(of: item), model.history.indices.contains(i) { app.sheet = .exchange(model.history[i]) }
        }
    }

    private func forget(_ item: WheelItem) {
        open = nil
        Task {
            if let gone = await model.forget(item.text, app: app) {
                Haptics.success()
                withAnimation { forgotten = gone }
                AccessibilityNotification.Announcement("Forgotten. Undo is available.").post()
            } else {
                Haptics.error()
            }
        }
    }

    private func undo(_ gone: ForgottenFact) {
        withAnimation { forgotten = nil }
        Task { if await model.restore(gone, app: app) { Haptics.success() } else { Haptics.error() } }
    }
}

#Preview {
    MemoryView(model: MemoryModel()).environment(AppModel(demo: true)).pendantBackground().preferredColorScheme(.dark)
}
