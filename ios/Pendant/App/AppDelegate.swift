import UIKit
import UserNotifications

/// Receives the APNs device token and notification taps, and hands them to `AppModel`.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    let model = AppModel.launch()

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        NotificationActions.register()
        // The Bluetooth link to the pendant. Also runs when iOS relaunches the app in the
        // background because the pendant needs it.
        if let pairing = model.pairing, !model.isDemo { PendantLink.shared.start(pairing: pairing) }
        if model.pairing != nil {
            // Already allowed earlier: refresh the token silently each launch (it can change).
            Task {
                let settings = await UNUserNotificationCenter.current().notificationSettings()
                if settings.authorizationStatus == .authorized { application.registerForRemoteNotifications() }
            }
        }
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        model.didRegister(deviceToken: deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        // Simulator or no push entitlement; nothing to do.
    }

    // Show banners while the app is open too.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        await MainActor.run { model.refreshToken += 1 }
        return [.banner, .sound, .list]
    }

    // Tapping a notification opens Home at that inbox item; its buttons (Snooze, Follow up,
    // Mark as read) do their thing without opening the app.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let api = await MainActor.run { model.api }
        if await NotificationActions.handle(response, api: api) { return }
        let id = response.notification.request.content.userInfo["inbox"] as? String
        await MainActor.run { model.openInbox(id) }
    }
}
