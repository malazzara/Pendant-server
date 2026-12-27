import SwiftUI

/// Every past question and answer, searchable; tap one for the full exchange.
struct HistorySearch: View {
    let model: MemoryModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var searching = true

    var body: some View {
        let items = model.filteredHistory(query)
        NavigationStack {
            List {
                if items.isEmpty {
                    ContentUnavailableView(query.isEmpty ? "No history yet" : "No matches", systemImage: "clock")
                        .listRowBackground(Color.clear)
                }
                ForEach(items, id: \.self) { item in
                    NavigationLink {
                        ExchangeDetailView(exchange: item)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.q).foregroundStyle(Color.pText).lineLimit(2)
                            Text(item.a).font(.subheadline).foregroundStyle(Color.pSecondary).lineLimit(1)
                            Text(Format.ago(item.date)).font(.caption).foregroundStyle(Color.pTertiary)
                        }
                        .padding(.vertical, 2)
                    }
                    .listRowBackground(Color.pCard)
                }
            }
            .scrollContentBackground(.hidden)
            .readableContentMargins()
            .pendantBackground()
            .searchable(text: $query, isPresented: $searching, prompt: "Search history")
            .navigationTitle("History")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
        }
    }
}
