import Foundation

@MainActor
@Observable
final class HomeModel {
    private(set) var status: AppStatus?
    private(set) var inbox: [InboxItem] = []
    private(set) var alarms: [Alarm] = []
    private(set) var loaded = false
    var error: String?
    var showEarlier = false

    /// Unread items plus today's briefing, newest first.
    var currentInbox: [InboxItem] {
        inbox.filter { !$0.isRead || ($0.isBriefing && Calendar.current.isDateInToday($0.date)) }
            .sorted { $0.t > $1.t }
    }

    var earlierInbox: [InboxItem] {
        let current = Set(currentInbox.map(\.id))
        return inbox.filter { !current.contains($0.id) }.sorted { $0.t > $1.t }
    }

    var jobs: [String] { status?.jobs ?? [] }
    var orbState: OrbState { jobs.isEmpty ? .idle : .thinking }

    func load(app: AppModel) async {
        let api = app.api
        do {
            async let s = api.status()
            async let i = api.inbox()
            async let a = api.alarms()
            let (status, inbox, alarms) = try await (s, i, a)
            self.status = status
            self.inbox = inbox.items
            self.alarms = alarms
            error = nil
        } catch {
            self.error = app.message(for: error)
        }
        loaded = true
    }

    func markRead(_ item: InboxItem, app: AppModel) async {
        guard !item.isRead else { return }
        if let i = inbox.firstIndex(where: { $0.id == item.id }) { inbox[i].read = true }
        do { try await app.api.markRead(item.id) } catch { self.error = app.message(for: error) }
    }
}
