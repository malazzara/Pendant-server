import Foundation
import UserNotifications

/// Buttons on the server's notifications (the server sets the category):
/// TIMER: Snooze 5 / 10 min. RESULT (a hand-off finished): Follow up, Mark as read.
enum NotificationActions {
    static func register() {
        let timer = UNNotificationCategory(identifier: "TIMER", actions: [
            UNNotificationAction(identifier: "SNOOZE_5", title: "Snooze 5 min", icon: .init(systemImageName: "zzz")),
            UNNotificationAction(identifier: "SNOOZE_10", title: "Snooze 10 min", icon: .init(systemImageName: "zzz")),
        ], intentIdentifiers: [])
        let result = UNNotificationCategory(identifier: "RESULT", actions: [
            UNTextInputNotificationAction(identifier: "FOLLOW_UP", title: "Follow up",
                                          icon: .init(systemImageName: "arrowshape.turn.up.right"),
                                          textInputButtonTitle: "Hand off", textInputPlaceholder: "What should it do next?"),
            UNNotificationAction(identifier: "MARK_READ", title: "Mark as read", icon: .init(systemImageName: "checkmark")),
        ], intentIdentifiers: [])
        UNUserNotificationCenter.current().setNotificationCategories([timer, result])
    }

    /// Runs a button's action. Returns false for a plain tap (the caller opens the app).
    static func handle(_ response: UNNotificationResponse, api: any PendantAPI) async -> Bool {
        let content = response.notification.request.content
        let info = content.userInfo
        switch response.actionIdentifier {
        case "SNOOZE_5", "SNOOZE_10":
            let minutes = response.actionIdentifier == "SNOOZE_5" ? 5 : 10
            let label = info["label"] as? String ?? content.body
            do {
                _ = try await api.addTimer(seconds: minutes * 60, label: label)
            } catch {
                await failed("Couldn't snooze", error)
            }
            return true
        case "FOLLOW_UP":
            let text = (response as? UNTextInputNotificationResponse)?.userText
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !text.isEmpty else { return true }
            let title = info["title"] as? String ?? "your task"
            // The job starts fresh, so give it what came back last time.
            let task = "Earlier you handed back this result for \"\(title)\": \(content.body)\n\nFollow-up: \(text)"
            do {
                _ = try await api.handoff(task: task, title: String("Follow-up: \(title)".prefix(60)))
            } catch {
                await failed("Couldn't hand off the follow-up", error)
            }
            return true
        case "MARK_READ":
            if let id = info["inbox"] as? String { try? await api.markRead(id) }
            return true
        default:
            return false
        }
    }

    /// The app may not be open, so say so with a notification.
    private static func failed(_ title: String, _ error: any Error) async {
        let note = UNMutableNotificationContent()
        note.title = title
        note.body = (error as? LocalizedError)?.errorDescription ?? "The server didn't answer."
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: note, trigger: nil))
    }
}
