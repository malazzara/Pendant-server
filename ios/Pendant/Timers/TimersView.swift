import SwiftUI

/// Timers and reminders that ring on the pendant. Swipe to delete, "+" to add.
struct TimersView: View {
    @Environment(AppModel.self) private var app
    @State private var model = TimersModel()
    @State private var adding = false

    var body: some View {
        NavigationStack {
            List {
                if let error = model.error {
                    ErrorBanner(message: error) { Task { await model.load(app: app) } }
                        .listRowBackground(Color.clear)
                }
                if model.loaded && model.alarms.isEmpty {
                    ContentUnavailableView("No timers or reminders", systemImage: "timer",
                                           description: Text("Tap + to set one. They ring on the pendant."))
                        .listRowBackground(Color.clear)
                }
                ForEach(model.alarms) { alarm in
                    AlarmRow(alarm: alarm)
                        .padding(.vertical, 4)
                        .listRowBackground(Color.pCard)
                        .swipeActions {
                            Button("Delete", systemImage: "trash", role: .destructive) {
                                Haptics.tap()
                                Task { await model.delete(alarm, app: app) }
                            }
                        }
                }
            }
            .scrollContentBackground(.hidden)
            .readableContentMargins()
            .pendantBackground()
            .navigationTitle("Timers")
            .toolbar {
                Button("Add", systemImage: "plus") { adding = true }
            }
            .refreshable { await model.load(app: app) }
            .task {
                while !Task.isCancelled {
                    await model.load(app: app)
                    try? await Task.sleep(for: .seconds(30))
                }
            }
            .sheet(isPresented: $adding) { AddAlarmSheet(model: model) }
        }
    }
}

#Preview {
    TimersView().environment(AppModel(demo: true)).preferredColorScheme(.dark)
}
