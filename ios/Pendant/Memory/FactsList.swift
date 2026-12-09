import SwiftUI

/// Long-term facts: edit inline, swipe to delete, drag to reorder, then Save the whole list.
struct FactsList: View {
    @Bindable var model: MemoryModel
    @Environment(AppModel.self) private var app

    var body: some View {
        List {
            Section {
                ForEach($model.facts) { $fact in
                    TextField("Something to remember", text: $fact.text, axis: .vertical)
                        .foregroundStyle(Color.pText)
                        .listRowBackground(Color.pCard)
                }
                .onDelete { model.delete(at: $0) }
                .onMove { model.move(from: $0, to: $1) }
                Button("Add a fact", systemImage: "plus.circle.fill") { model.addFact() }
                    .foregroundStyle(Color.pLink)
                    .listRowBackground(Color.pCard)
            } footer: {
                Text("The assistant uses these in every conversation, on the pendant and here.")
            }
        }
        .scrollContentBackground(.hidden)
        .readableContentMargins()
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { EditButton() }
            ToolbarItem(placement: .topBarTrailing) {
                if model.isDirty {
                    Button(model.saving ? "Saving…" : "Save") {
                        Task {
                            if await model.save(app: app) { Haptics.success() } else { Haptics.error() }
                        }
                    }
                    .disabled(model.saving)
                    .fontWeight(.semibold)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if model.isDirty { Button("Undo", systemImage: "arrow.uturn.backward") { model.revert() } }
            }
        }
    }
}
