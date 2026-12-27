import SwiftUI

/// Turn the dial and start, with everything that's set listed below. They ring on the pendant.
struct TimersView: View {
    let model: TimersModel
    @Environment(AppModel.self) private var app
    @AppStorage("timerMinutes") private var minutes = 15
    @State private var starting = false

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            if w >= Layout.twoColumn || w > h * 1.15 {
                HStack(spacing: 0) {
                    dial(side: max(120, min(w * 0.5 - 48, h - 96, 420))).frame(width: w * 0.5, height: h)
                    list.contentMargins(.top, 14, for: .scrollContent).frame(width: w * 0.5)
                }
            } else {
                VStack(spacing: 16) {
                    dial(side: max(180, min(w - 64, 360, h * 0.45))).padding(.top, 14)
                    list
                }
            }
        }
        .task {
            while !Task.isCancelled {
                await model.load(app: app)
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private func dial(side: CGFloat) -> some View {
        VStack(spacing: 14) {
            TimerDial(minutes: $minutes, side: side)
            HStack(spacing: 10) {
                Button { step(-1) } label: { Image(systemName: "minus") }
                    .accessibilityLabel("One minute less")
                    .disabled(minutes <= TimerDial.range.lowerBound)
                Button { start() } label: { Text("Start \(minutes) min").frame(minWidth: 150) }
                    .buttonStyle(.lightPill)
                    .disabled(starting)
                Button { step(1) } label: { Image(systemName: "plus") }
                    .accessibilityLabel("One minute more")
                    .disabled(minutes >= TimerDial.range.upperBound)
            }
            .buttonStyle(.pill)
            .buttonRepeatBehavior(.enabled)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        }
        .frame(maxWidth: .infinity)
    }

    private var list: some View {
        List {
            Group {
                if let error = model.error {
                    ErrorBanner(message: error) { Task { await model.load(app: app) } }
                }
                ForEach(model.alarms) { alarm in
                    AlarmRow(alarm: alarm)
                        .swipeActions { deleteButton(alarm) }
                        .contextMenu { deleteButton(alarm) }
                }
                Button { app.sheet = .newAlarm(AlarmDraft(isReminder: true)) } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "plus").frame(width: 30)
                        Text("Reminder or longer timer")
                    }
                    .foregroundStyle(Color.pLink)
                    .frame(minHeight: 44)
                }
            }
            .listRowInsets(EdgeInsets(top: 6, leading: 24, bottom: 6, trailing: 24))
            .listRowBackground(Color.black)
            .listRowSeparatorTint(.pHairline)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollIndicators(.hidden)
        .readableContentMargins()
        .animation(.snappy, value: model.alarms)
        .refreshable { await model.load(app: app) }
    }

    private func deleteButton(_ alarm: Alarm) -> some View {
        Button("Delete", systemImage: "trash", role: .destructive) {
            Haptics.tap()
            Task { await model.delete(alarm, app: app) }
        }
    }

    private func step(_ by: Int) {
        minutes = min(TimerDial.range.upperBound, max(TimerDial.range.lowerBound, minutes + by))
        Haptics.step()
    }

    private func start() {
        starting = true
        Task {
            if await model.addTimer(seconds: minutes * 60, label: "\(minutes) minute timer", app: app) {
                Haptics.success()
            } else {
                Haptics.error()
            }
            starting = false
        }
    }
}

#Preview {
    TimersView(model: TimersModel()).environment(AppModel(demo: true)).pendantBackground().preferredColorScheme(.dark)
}
