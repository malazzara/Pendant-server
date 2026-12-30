import SwiftUI

/// Every fact in a plain list: edit inline, swipe to delete, drag to reorder, then Save.
struct FactsEditor: View {
    @Bindable var model: MemoryModel
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let error = model.error { ErrorBanner(message: error).listRowBackground(Color.clear) }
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
                    Text("The assistant uses these in every conversation, on the pendant and here. Touch and hold a fact to move it.")
                }
            }
            .scrollContentBackground(.hidden)
            .readableContentMargins()
            .pendantBackground()
            .navigationTitle("About you")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(model.isDirty ? "Cancel" : "Close") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) { EditButton() }
                ToolbarItem(placement: .confirmationAction) {
                    Button(model.saving ? "Saving…" : "Save") {
                        Task {
                            if await model.save(app: app) {
                                Haptics.success()
                                dismiss()
                            } else {
                                Haptics.error()
                            }
                        }
                    }
                    .disabled(model.saving || !model.isDirty)
                }
            }
        }
        // Don't lose edits to a stray swipe; Cancel drops them on purpose.
        .interactiveDismissDisabled(model.isDirty)
        .onDisappear { if !model.saving { model.revert() } }
    }
}

#Preview {
    FactsEditor(model: MemoryModel()).environment(AppModel(demo: true)).preferredColorScheme(.dark)
}
