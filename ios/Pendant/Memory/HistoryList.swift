import SwiftUI

/// Past questions and answers, searchable; tap one for the full exchange.
struct HistoryList: View {
    let model: MemoryModel
    @State private var query = ""

    var body: some View {
        let items = model.filteredHistory(query)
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
        .searchable(text: $query, prompt: "Search history")
    }
}
