import Foundation

@MainActor
@Observable
final class TimersModel {
    private(set) var alarms: [Alarm] = []
    private(set) var loaded = false
    var error: String?

    func load(app: AppModel) async {
        do {
            alarms = try await app.api.alarms()
            error = nil
        } catch {
            self.error = app.message(for: error)
        }
        loaded = true
    }

    func delete(_ alarm: Alarm, app: AppModel) async {
        alarms.removeAll { $0.id == alarm.id }
        do { alarms = try await app.api.deleteAlarm(alarm.id) } catch {
            self.error = app.message(for: error)
            await load(app: app)
        }
    }

    func addTimer(seconds: Int, label: String, app: AppModel) async -> Bool {
        do {
            alarms = try await app.api.addTimer(seconds: seconds, label: label)
            return true
        } catch {
            self.error = app.message(for: error)
            return false
        }
    }

    func addReminder(at date: Date, label: String, app: AppModel) async -> Bool {
        do {
            alarms = try await app.api.addReminder(when: Format.reminderString(date), label: label)
            return true
        } catch {
            self.error = app.message(for: error)
            return false
        }
    }
}
