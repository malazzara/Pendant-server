import SwiftUI

/// Pairing on first launch, the tabs after that.
struct RootView: View {
    @Environment(AppModel.self) private var app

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
    }
}

struct MainTabView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        TabView(selection: $app.selectedTab) {
            Tab("Home", systemImage: "circle.circle.fill", value: .home) { Text("Home") }
            Tab("Ask", systemImage: "bubble.left.and.text.bubble.right.fill", value: .ask) { Text("Ask") }
            Tab("Timers", systemImage: "timer", value: .timers) { Text("Timers") }
            Tab("Memory", systemImage: "brain", value: .memory) { Text("Memory") }
            Tab("Settings", systemImage: "gearshape.fill", value: .settings) { Text("Settings") }
        }
    }
}

#Preview {
    RootView().environment(AppModel(demo: true)).preferredColorScheme(.dark)
}
