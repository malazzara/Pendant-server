import SwiftUI

/// The full text of an inbox item.
struct InboxDetailView: View {
    let item: InboxItem
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(item.date.formatted(date: .abbreviated, time: .shortened))
                        .font(.subheadline).foregroundStyle(Color.pTertiary)
                    Text(item.text).font(.body).foregroundStyle(Color.pText).textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            .pendantBackground()
            .navigationTitle(item.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .topBarLeading) { ShareLink(item: "\(item.title)\n\n\(item.text)") }
            }
        }
    }
}
