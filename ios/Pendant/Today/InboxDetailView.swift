import SwiftUI

/// The full text of a result. Needs a navigation stack around it.
struct InboxDetailView: View {
    let item: InboxItem
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(item.shortTitle).font(.title2.weight(.semibold)).foregroundStyle(Color.pText)
                Text(item.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.subheadline).foregroundStyle(Color.pTertiary)
                Text(item.text).font(.body).lineSpacing(4).foregroundStyle(Color.pText).textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
            .readableWidth()
        }
        .pendantBackground()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { ShareLink(item: "\(item.title)\n\n\(item.text)") }
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
    }
}
