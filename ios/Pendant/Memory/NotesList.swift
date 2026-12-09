import SwiftUI

/// Notes the assistant has written, grouped by topic.
struct NotesList: View {
    let groups: [(topic: String, items: [String])]

    var body: some View {
        List {
            if groups.isEmpty {
                ContentUnavailableView("No notes yet", systemImage: "note.text",
                                       description: Text("Ask the pendant to note something down."))
                    .listRowBackground(Color.clear)
            }
            ForEach(groups, id: \.topic) { group in
                Section(group.topic) {
                    ForEach(Array(group.items.enumerated()), id: \.offset) { _, text in
                        Text(text)
                            .foregroundStyle(Color.pText)
                            .textSelection(.enabled)
                            .listRowBackground(Color.pCard)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .readableContentMargins()
    }
}

#Preview {
    NotesList(groups: [("Suppliers", ["Carolina Dairy: $3.42/lb"]), ("Menu ideas", ["White pie special"])])
        .pendantBackground().preferredColorScheme(.dark)
}
