import Foundation

/// The three screens in the dock.
enum AppTab: String, Hashable, CaseIterable {
    case today = "Today", timers = "Timers", memory = "Memory"
}

/// Everything that opens over them. One at a time, from anywhere in the app.
enum AppSheet: Identifiable, Hashable {
    case chat
    case settings
    /// Battery, connection, firmware and Find pendant.
    case pendant
    case result(InboxItem)
    case earlierResults
    /// The next 12 hours as a list, for a day too full for the ring.
    case dayList
    case newAlarm(AlarmDraft)
    case editFacts
    case searchHistory
    case exchange(Exchange)

    var id: Self { self }
}

struct AlarmDraft: Hashable {
    var isReminder = false
    var label = ""
}
