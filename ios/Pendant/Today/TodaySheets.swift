import SwiftUI

/// Battery, connection, signal, firmware and Find pendant.
struct PendantSheet: View {
    let status: AppStatus?
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                PendantCard(status: status) {
                    do { try await app.api.findPendant(); return true } catch { return false }
                }
                .padding()
                .readableWidth()
            }
            .pendantBackground()
            .navigationTitle("Pendant")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Results you've already read, newest first.
struct EarlierResultsSheet: View {
    let items: [InboxItem]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(items) { item in
                NavigationLink { InboxDetailView(item: item) } label: { InboxRow(item: item) }
                    .listRowBackground(Color.pCard)
            }
            .scrollContentBackground(.hidden)
            .readableContentMargins()
            .pendantBackground()
            .navigationTitle("Earlier results")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

/// Everything in the next 12 hours, for a day too full to read on the ring.
struct DayListSheet: View {
    let alarms: [Alarm]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(Day.items(alarms, now: .now)) { alarm in
                AlarmRow(alarm: alarm).listRowBackground(Color.black)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .readableContentMargins()
            .pendantBackground()
            .navigationTitle("Next 12 hours")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}
