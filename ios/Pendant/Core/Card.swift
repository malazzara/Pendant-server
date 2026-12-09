import SwiftUI

/// A rounded dark card with an optional small heading.
struct Card<Content: View>: View {
    var title: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.pTertiary)
                    .textCase(.uppercase)
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Theme.spacing)
        .background(Color.pCard, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
    }
}

/// Large rounded screen title used at the top of each tab.
struct ScreenTitle: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(.largeTitle, design: .rounded, weight: .bold))
            .foregroundStyle(Color.pText)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// An inline error line with a retry, shown when a load fails.
struct ErrorBanner: View {
    let message: String
    var retry: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.pAmber)
            Text(message).foregroundStyle(Color.pSecondary).font(.subheadline)
            Spacer()
            if let retry { Button("Retry", action: retry).foregroundStyle(Color.pLink) }
        }
        .padding(12)
        .background(Color.pCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
