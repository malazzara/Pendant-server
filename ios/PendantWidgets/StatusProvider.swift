import Foundation
import WidgetKit

/// One moment of the pendant: battery, whether it's checked in lately, and the next timer.
struct StatusEntry: TimelineEntry {
    struct NextTimer: Hashable {
        var label: String
        var end: Date
    }

    var date: Date
    var paired: Bool
    var battery: Int?
    var charging = false
    var online = false
    var next: NextTimer?
    var unread = 0

    static let sample = StatusEntry(date: .now, paired: true, battery: 72, charging: false, online: true,
                                    next: NextTimer(label: "Dough", end: .now.addingTimeInterval(14 * 60 + 32)),
                                    unread: 2)
}

struct StatusProvider: TimelineProvider {
    func placeholder(in context: Context) -> StatusEntry { .sample }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (StatusEntry) -> Void) {
        if context.isPreview { return completion(.sample) }
        Task { completion(await Self.load()) }
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<StatusEntry>) -> Void) {
        Task {
            let entry = await Self.load()
            // Check again in 15 minutes, or right after the next timer rings.
            var refresh = Date.now.addingTimeInterval(15 * 60)
            if let end = entry.next?.end, end < refresh { refresh = end.addingTimeInterval(2) }
            completion(Timeline(entries: [entry], policy: .after(refresh)))
        }
    }

    private static func load() async -> StatusEntry {
        guard let pairing = Keychain.load() else { return StatusEntry(date: .now, paired: false) }
        let api = LiveAPI(pairing: pairing)
        async let status = try? api.status()
        async let alarms = try? api.alarms()
        let (s, a) = await (status, alarms)
        let now = Date.now
        let next = (a ?? []).filter { $0.date > now }.min { $0.date < $1.date }
        return StatusEntry(date: now, paired: true,
                           battery: s?.pendant?.battery,
                           charging: s?.pendant?.charging ?? false,
                           online: s?.pendant?.isOnline(now: now) ?? false,
                           next: next.map { .init(label: $0.label.isEmpty ? ($0.isTimer ? "Timer" : "Reminder") : $0.label, end: $0.date) },
                           unread: s?.unread ?? 0)
    }
}
