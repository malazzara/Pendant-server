import SwiftUI

/// One inbox line: icon, title, age, first lines of text, unread dot.
struct InboxRow: View {
    let item: InboxItem

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: item.isBriefing ? "sun.max.fill" : "checkmark.circle.fill")
                .font(.title3)
                .foregroundStyle(item.isBriefing ? Color.pAmber : Color.pGreen)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(item.title).font(.body.weight(item.isRead ? .regular : .semibold))
                        .foregroundStyle(Color.pText).lineLimit(1)
                    Spacer()
                    Text(Format.ago(item.date)).font(.caption).foregroundStyle(Color.pTertiary)
                }
                Text(item.text).font(.subheadline).foregroundStyle(Color.pSecondary).lineLimit(2)
            }
            if !item.isRead {
                Circle().fill(Color.pAccent).frame(width: 8, height: 8).padding(.top, 6)
                    .accessibilityLabel("Unread")
            }
        }
        .contentShape(Rectangle())
    }
}
