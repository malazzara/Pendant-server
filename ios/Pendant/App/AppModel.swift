import SwiftUI
import UserNotifications

/// App-wide state: pairing, the API to use, the selected tab, and push registration.
@MainActor
@Observable
final class AppModel {
    private(set) var pairing: Pairing?
    private(set) var api: any PendantAPI
    private(set) var isDemo: Bool

    var selectedTab: AppTab = .today
    var sheet: AppSheet?
    /// Set by "Talk to Pendant": the orb starts listening hands-free as soon as it's showing.
    var talkRequested = false
    /// Inbox item to open on Today (set when a push notification is tapped).
    var focusInboxID: String?
    /// Bumped when something else changed server data that Today shows (e.g. a push arrived).
    var refreshToken = 0

    private(set) var pushRegistered = false
    private var deviceToken: String?

    var isPaired: Bool { pairing != nil || isDemo }

    init(demo: Bool = false) {
        isDemo = demo
        if demo {
            api = DemoAPI()
        } else if let saved = Keychain.load() {
            pairing = saved
            api = LiveAPI(pairing: saved)
        } else {
            api = DemoAPI()   // unused until paired
        }
    }

    /// The running app's model, for intents that open the app (e.g. Talk to Pendant).
    private(set) static var current: AppModel?

    static func launch() -> AppModel {
        let model = makeModel()
        current = model
        return model
    }

    private static func makeModel() -> AppModel {
        #if DEBUG
        // Simulator helpers: `-demo` uses sample data, `-tab ask|timers|memory|settings` opens a tab.
        let args = ProcessInfo.processInfo.arguments
        let model = AppModel(demo: args.contains("-demo"))
        if let i = args.firstIndex(of: "-tab"), i + 1 < args.count {
            switch args[i + 1] {
            case "ask": model.sheet = .chat
            case "settings": model.sheet = .settings
            case "timers": model.selectedTab = .timers
            case "memory": model.selectedTab = .memory
            default: break
            }
        }
        return model
        #else
        return AppModel()
        #endif
    }

    // MARK: pairing

    func pair(_ new: Pairing) {
        Keychain.save(new)
        pairing = new
        api = LiveAPI(pairing: new)
        selectedTab = .today
        PendantLink.shared.start(pairing: new)
        Task { await enablePush() }
    }

    func forget() {
        PendantLink.shared.forget()
        Keychain.delete()
        sheet = nil
        pairing = nil
        isDemo = false
        pushRegistered = false
        api = DemoAPI()
    }

    /// Turns an error into a message to show; a 401 means the token changed, so go back to pairing.
    func message(for error: Error) -> String? {
        if error is CancellationError { return nil }
        if let e = error as? APIError, e == .unauthorized {
            forget()
            return nil
        }
        return error.localizedDescription
    }

    // MARK: push

    /// Ask for permission, then register with APNs. The token arrives in `didRegister(deviceToken:)`.
    func enablePush() async {
        guard pairing != nil else { return }
        let center = UNUserNotificationCenter.current()
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        guard granted else { return }
        UIApplication.shared.registerForRemoteNotifications()
    }

    func didRegister(deviceToken data: Data) {
        deviceToken = data.map { String(format: "%02x", $0) }.joined()
        Task { await sendDeviceToken() }
    }

    func sendDeviceToken() async {
        guard let token = deviceToken, pairing != nil else { return }
        #if DEBUG
        let sandbox = true
        #else
        let sandbox = false
        #endif
        do {
            _ = try await api.registerPush(token: token, sandbox: sandbox, name: UIDevice.current.name)
            pushRegistered = true
        } catch {
            _ = message(for: error)
        }
    }

    func openInbox(_ id: String?) {
        sheet = nil
        selectedTab = .today
        focusInboxID = id
        refreshToken += 1
    }
}
