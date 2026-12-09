import SwiftUI

/// Finished jobs and the briefing. Tapping one opens it and marks it read.
struct InboxCard: View {
    let items: [InboxItem]
    let earlier: [InboxItem]
    @Binding var showEarlier: Bool
    var highlighted: String?
    let onOpen: (InboxItem) -> Void

    var body: some View {
        Card(title: "Inbox") {
            VStack(spacing: 0) {
                if items.isEmpty {
                    Text("Nothing new.").foregroundStyle(Color.pSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 4)
                }
                rows(items)
                if !earlier.isEmpty {
                    Button(showEarlier ? "Hide earlier" : "Show earlier (\(earlier.count))") {
                        withAnimation { showEarlier.toggle() }
                    }
                    .font(.subheadline).foregroundStyle(Color.pLink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 10)
                    if showEarlier { rows(earlier) }
                }
            }
        }
    }

    private func rows(_ list: [InboxItem]) -> some View {
        ForEach(list) { item in
            Button { onOpen(item) } label: {
                InboxRow(item: item)
                    .padding(.vertical, 10)
                    .padding(.horizontal, 8)
                    .background(highlighted == item.id ? Color.pAccent.opacity(0.22) : .clear,
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .id(item.id)
        }
    }
}
