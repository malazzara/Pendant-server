import SwiftUI

/// The orb, the pendant's status, running jobs, what's next, and the inbox.
struct HomeView: View {
    @Environment(AppModel.self) private var app
    @State private var model = HomeModel()
    @State private var opened: InboxItem?
    @State private var highlighted: String?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: Theme.spacing) {
                    OrbView(state: model.orbState, size: 110)
                        .padding(.top, 8)
                    Text(model.jobs.isEmpty ? "Idle" : "Working")
                        .font(.system(.subheadline, design: .rounded, weight: .medium))
                        .foregroundStyle(Color.pTertiary)
                        .padding(.top, -12)

                    if let error = model.error {
                        ErrorBanner(message: error) { Task { await model.load(app: app) } }
                    }
                    PendantCard(status: model.status)
                    if !model.jobs.isEmpty { WorkingOnCard(jobs: model.jobs) }
                    if !model.alarms.isEmpty {
                        UpNextCard(alarms: model.alarms) { app.selectedTab = .timers }
                    }
                    InboxCard(items: model.currentInbox, earlier: model.earlierInbox,
                              showEarlier: $model.showEarlier, highlighted: highlighted) { item in
                        Haptics.tap()
                        opened = item
                        Task { await model.markRead(item, app: app) }
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
            }
            .refreshable { await model.load(app: app) }
            .onChange(of: model.inbox) { scrollToFocus(proxy) }
            .onChange(of: app.focusInboxID) { scrollToFocus(proxy) }
        }
        .pendantBackground()
        .task(id: app.refreshToken) {
            // Refresh every 30 s while visible; cancelled when the tab goes away.
            while !Task.isCancelled {
                await model.load(app: app)
                try? await Task.sleep(for: .seconds(30))
            }
        }
        .sheet(item: $opened) { InboxDetailView(item: $0) }
    }

    private func scrollToFocus(_ proxy: ScrollViewProxy) {
        guard let id = app.focusInboxID, model.inbox.contains(where: { $0.id == id }) else { return }
        if !model.currentInbox.contains(where: { $0.id == id }) { model.showEarlier = true }
        app.focusInboxID = nil
        withAnimation { proxy.scrollTo(id, anchor: .center) }
        highlighted = id
        Task {
            try? await Task.sleep(for: .seconds(2))
            withAnimation { highlighted = nil }
        }
    }
}

#Preview {
    HomeView().environment(AppModel(demo: true)).preferredColorScheme(.dark)
}
