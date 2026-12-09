import SwiftUI

@main
struct PendantApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(delegate.model)
                .preferredColorScheme(.dark)
                .tint(.pLink)
        }
    }
}
