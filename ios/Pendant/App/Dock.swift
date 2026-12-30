import SwiftUI

/// Today / Timers / Memory as plain words. On Today the last spot types to the assistant; on the
/// other two it holds the small orb (drawn by `MainView`).
struct Dock: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(spacing: 4) {
            HStack(spacing: 4) {
                ForEach(AppTab.allCases, id: \.self) { tab in
                    let on = app.selectedTab == tab
                    Button {
                        guard !on else { return }
                        Haptics.tap()
                        app.selectedTab = tab
                    } label: {
                        Text(tab.rawValue)
                            .font(.body.weight(.medium))
                            .foregroundStyle(on ? Color.pText : Color.pTertiary)
                            .lineLimit(1)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 48)
                            .contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(on ? .isSelected : [])
                    .accessibilityShowsLargeContentViewer { Text(tab.rawValue) }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isTabBar)
            ZStack {
                if app.selectedTab == .today {
                    Button { app.sheet = .chat } label: {
                        Image(systemName: "keyboard")
                            .font(.body)
                            .foregroundStyle(Color.pSecondary)
                            .frame(width: 48, height: 48)
                            .background(Color.pCard, in: Circle())
                    }
                    .accessibilityLabel("Chat")
                    .accessibilityHint("Type a question, hand off a job, or see the conversation.")
                    .transition(.opacity)
                } else {
                    Color.clear.orbSlot(.dock)
                }
            }
            .frame(width: 52, height: 52)
            .padding(.leading, 8)
        }
        .buttonStyle(.plain)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .frame(maxWidth: .infinity)
        .frame(height: 64)
    }
}
