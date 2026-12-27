import SwiftUI

/// The day on a ring around the orb. While you talk, the ring becomes the waveform, and your
/// words and the answer take the place of the number. The orb itself is drawn by `MainView`,
/// which also moves it to the dock on the other screens.
struct TodayView: View {
    let model: TodayModel
    let timers: TimersModel
    let talk: AskModel
    @Environment(AppModel.self) private var app
    @State private var selection: DaySelection = .next
    @State private var lastTouch = Date.distantPast
    @ScaledMetric(relativeTo: .title) private var headerHeight: CGFloat = 176

    private var talking: Bool { talk.stage != .off }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            if w >= Layout.twoColumn || w > h * 1.15 {
                // iPhone Duo open, or landscape: the ring on one half, everything else on the other.
                HStack(spacing: 0) {
                    ring(side: max(120, min(w * 0.5 - 24, h - 16, 460)))
                        .frame(width: w * 0.5, height: h)
                    VStack(spacing: 0) {
                        header(height: h * 0.45).padding(.bottom, 14)
                        lower
                    }
                    .frame(width: w * 0.5)
                }
            } else {
                let top = min(headerHeight, h * 0.36)
                VStack(spacing: 0) {
                    header(height: top)
                    let side = max(180, min(w - 24, 400, (h - top) * 0.68))
                    ring(side: side)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                    lower
                }
            }
        }
        .task(id: app.refreshToken) {
            // Refresh every 30 s while visible; cancelled on the other screens.
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(for: .seconds(30))
            }
        }
        .task(id: lastTouch) {
            // Let go of the ring and it drifts back to what's next.
            guard selection != .next else { return }
            try? await Task.sleep(for: .seconds(10))
            if !Task.isCancelled { selection = .next }
        }
        .onChange(of: talk.stage) { _, new in
            // An answer often sets a timer or starts a job: show it as soon as it's there.
            if new == .done || new == .off { Task { await load() } }
        }
        .onChange(of: model.inbox) { openTapped() }
        .onChange(of: app.focusInboxID, initial: true) { openTapped() }
    }

    // MARK: pieces

    private func header(height: CGFloat) -> some View {
        ZStack(alignment: .bottomLeading) {
            if let turn = talk.turn {
                TalkHeader(turn: turn, stage: talk.stage)
                    .id(turn.id)
                    .transition(.opacity)
            } else if !talking {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    DayHeader(focus: Day.focus(selection, alarms: timers.alarms, now: context.date), height: height)
                }
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .padding(.horizontal, 24)
        .frame(height: height)
        .animation(.easeInOut(duration: 0.3), value: talk.turn?.id)
    }

    private func ring(side: CGFloat) -> some View {
        ZStack {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                DayRing(alarms: timers.alarms, focus: Day.focus(selection, alarms: timers.alarms, now: context.date),
                        now: context.date, side: side, onDrag: scrub, onStep: step)
            }
            .opacity(talking ? 0 : 1)
            .allowsHitTesting(!talking)
            .accessibilityHidden(talking)
            WaveRing(stage: talk.stage, level: { talk.micLevel })
                .opacity(talking ? 1 : 0)
            if !model.jobs.isEmpty && !talking {
                JobSpark().transition(.opacity)
            }
            Color.clear
                .orbSlot(.ring)
                .padding(side * 0.33)
        }
        .frame(width: side, height: side)
        .animation(.easeInOut(duration: 0.4), value: talking)
    }

    @ViewBuilder private var lower: some View {
        if talking {
            TalkFooter(talk: talk).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else {
            VStack(spacing: 0) {
                ActivityList(model: model, inNext12Hours: Day.items(timers.alarms, now: .now).count, refresh: load)
                StatusLine(status: model.status)
            }
        }
    }

    // MARK: actions

    private func load() async {
        async let a: Void = model.load(app: app)
        async let b: Void = timers.load(app: app)
        _ = await (a, b)
    }

    private func scrub(to degrees: Double) {
        lastTouch = .now
        let now = Date.now
        let near = Day.items(timers.alarms, now: now)
            .map { ($0.id, abs(Ring.turn(from: Day.degrees(to: $0.date, now: now), to: degrees))) }
            .min { $0.1 < $1.1 }
        if let near, near.1 < 9 {
            guard selection != .item(near.0) else { return }
            selection = .item(near.0)
            Haptics.land()
        } else {
            // Steps of five minutes on the clock.
            let t = (Day.date(at: degrees, now: now).timeIntervalSince1970 / 300).rounded() * 300
            let time = DaySelection.time(Date(timeIntervalSince1970: t))
            guard selection != time else { return }
            selection = time
            Haptics.step()
        }
    }

    private func step(_ by: Int) {
        let now = Date.now
        let items = Day.items(timers.alarms, now: now)
        guard !items.isEmpty else { return }
        let current = items.firstIndex { $0.id == Day.focus(selection, alarms: timers.alarms, now: now).itemID }
        let next = min(items.count - 1, max(0, (current ?? -by) + by))
        lastTouch = .now
        selection = .item(items[next].id)
        Haptics.land()
    }

    /// A notification was tapped: open its result once it has loaded.
    private func openTapped() {
        guard let id = app.focusInboxID, let item = model.inbox.first(where: { $0.id == id }) else { return }
        app.focusInboxID = nil
        app.sheet = .result(item)
    }
}

#Preview {
    MainView().environment(AppModel(demo: true)).preferredColorScheme(.dark)
}
