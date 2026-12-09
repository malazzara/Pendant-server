import SwiftUI
import UserNotifications

/// Pairing on first launch, the tabs after that.
struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if app.isPaired {
                MainTabView()
                    .transition(.opacity)
            } else {
                WelcomeView()
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.4), value: app.isPaired)
        .onChange(of: scenePhase) {
            guard scenePhase == .active, app.isPaired else { return }
            // Back in front: clear the badge and refresh what Home shows.
            UNUserNotificationCenter.current().setBadgeCount(0)
            app.refreshToken += 1
        }
    }
}

#Preview {
    RootView().environment(AppModel(demo: true)).preferredColorScheme(.dark)
}
