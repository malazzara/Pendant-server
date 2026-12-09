import SwiftUI

/// What it knows about you, notes, and past exchanges.
struct MemoryView: View {
    @Environment(AppModel.self) private var app
    @State private var model = MemoryModel()
    @State private var section: Section = .facts

    enum Section: String, CaseIterable { case facts = "About you", notes = "Notes", history = "History" }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Section", selection: $section) {
                    ForEach(Section.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .readableWidth()
                .padding(.bottom, 8)

                if let error = model.error {
                    ErrorBanner(message: error) { Task { await model.load(app: app) } }.padding(.horizontal).readableWidth()
                }
                switch section {
                case .facts: FactsList(model: model)
                case .notes: NotesList(groups: model.noteGroups)
                case .history: HistoryList(model: model)
                }
            }
            .pendantBackground()
            .navigationTitle("Memory")
            .refreshable { await model.load(app: app) }
            .task { await model.load(app: app) }
        }
    }
}

#Preview {
    MemoryView().environment(AppModel(demo: true)).preferredColorScheme(.dark)
}
