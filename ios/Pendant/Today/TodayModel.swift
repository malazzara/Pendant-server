import Foundation

/// The pendant's status, running jobs and finished results. Timers and reminders live in
/// `TimersModel`, shared with the Timers screen.
@MainActor
@Observable
final class TodayModel {
    private(set) var status: AppStatus?
    private(set) var inbox: [InboxItem] = []
    var error: String?

    var unread: [InboxItem] { inbox.filter { !$0.isRead }.sorted { $0.t > $1.t } }
    var earlier: [InboxItem] { inbox.filter(\.isRead).sorted { $0.t > $1.t } }
    var jobs: [String] { status?.jobs ?? [] }

    func load(app: AppModel) async {
        let api = app.api
        do {
            async let s = api.status()
            async let i = api.inbox()
            let (status, inbox) = try await (s, i)
            self.status = status
            self.inbox = inbox.items
            error = nil
        } catch {
            self.error = app.message(for: error)
        }
    }

    func markRead(_ item: InboxItem, app: AppModel) async {
        guard !item.isRead else { return }
        if let i = inbox.firstIndex(where: { $0.id == item.id }) { inbox[i].read = true }
        do { try await app.api.markRead(item.id) } catch { self.error = app.message(for: error) }
    }
}
