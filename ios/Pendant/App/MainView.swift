import SwiftUI

/// The three screens, the dock, and the one orb they share.
struct MainView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @State private var today = TodayModel()
    @State private var timers = TimersModel()
    @State private var memory = MemoryModel()
    @State private var talk = AskModel()
    @State private var lastSheet: AppSheet?
    @FocusState private var typing: Bool

    /// Talking takes over Today: the dock steps aside, and a typing field takes its place at the end.
    private var talkingOnToday: Bool { app.selectedTab == .today && talk.stage != .off }

    var body: some View {
        @Bindable var app = app
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                screen.frame(maxWidth: .infinity, maxHeight: .infinity)
                Dock()
                    .opacity(talkingOnToday ? 0 : 1)
                    .allowsHitTesting(!talkingOnToday)
                    .accessibilityHidden(talkingOnToday)
            }
            .overlayPreferenceValue(OrbSlotKey.self) { slots in
                GeometryReader { proxy in
                    let slot: OrbSlot = app.selectedTab == .today ? .ring : .dock
                    let anchor = slots[slot] ?? slots.values.first
                    TalkOrb(talk: talk, slot: slot, frame: anchor.map { proxy[$0] } ?? .zero) {
                        if app.selectedTab != .today { app.selectedTab = .today }
                    }
                    .accessibilitySortPriority(-1)   // read after the screen itself
                }
            }
            // The ring and orb hold still when the keyboard opens; only the field moves.
            .ignoresSafeArea(.keyboard)

            if talkingOnToday && talk.stage == .done {
                Composer(model: talk, placeholder: "Type, or hold the orb again", focus: $typing) { EmptyView() }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 8)
                    .readableWidth()
                    .background(typing ? Color.black : .clear)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.3), value: talkingOnToday)
        .animation(.easeInOut(duration: 0.3), value: talk.stage == .done)
        .animation(.easeInOut(duration: 0.25), value: app.selectedTab)
        .pendantBackground()
        .sheet(item: $app.sheet, onDismiss: sheetClosed) { sheet(for: $0) }
        .onChange(of: app.sheet) { _, new in if let new { lastSheet = new } }
        .onChange(of: app.talkRequested, initial: true) {
            // "Talk to Pendant" (Action Button, Siri, Control Center): start listening right away.
            guard app.talkRequested else { return }
            app.talkRequested = false
            app.sheet = nil
            app.selectedTab = .today
            Task { await talk.startListening(app: app, handsFree: true) }
        }
        .onChange(of: scenePhase) { if scenePhase == .background { talk.endVoice() } }
    }

    @ViewBuilder private var screen: some View {
        switch app.selectedTab {
        case .today: TodayView(model: today, timers: timers, talk: talk).transition(.opacity)
        case .timers: TimersView(model: timers).transition(.opacity)
        case .memory: MemoryView(model: memory).transition(.opacity)
        }
    }

    @ViewBuilder private func sheet(for sheet: AppSheet) -> some View {
        switch sheet {
        case .chat: AskView(model: talk)
        case .settings: SettingsView()
        case .pendant: PendantSheet(status: today.status)
        case .result(let item):
            NavigationStack { InboxDetailView(item: item) }
                .task { await today.markRead(item, app: app) }
        case .earlierResults: EarlierResultsSheet(items: today.earlier)
        case .dayList: DayListSheet(alarms: timers.alarms)
        case .newAlarm(let draft): AddAlarmSheet(model: timers, draft: draft)
        case .editFacts: FactsEditor(model: memory)
        case .searchHistory: HistorySearch(model: memory)
        case .exchange(let exchange): 
            NavigationStack {
                ExchangeDetailView(exchange: exchange)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { app.sheet = nil } } }
            }
        }
    }

    /// Back from the chat: an answer you've read there doesn't need showing again, and one still
    /// coming belongs on Today.
    private func sheetClosed() {
        guard app.sheet == nil else { return }
        if talk.stage.isBusy { app.selectedTab = .today } else if lastSheet == .chat { talk.closeTurn() }
    }
}

#Preview {
    MainView().environment(AppModel(demo: true)).preferredColorScheme(.dark)
}
