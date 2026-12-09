import AppIntents

/// Ready-made shortcuts: they show up in Siri, Spotlight, Shortcuts and the Action Button
/// without any setup. The phrases are a public contract once shipped: add, don't rename.
struct PendantShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskPendantIntent(),
            phrases: ["Ask \(.applicationName)", "Ask \(.applicationName) a question"],
            shortTitle: "Ask Pendant",
            systemImageName: "bubble.left.and.text.bubble.right"
        )
        AppShortcut(
            intent: HandOffIntent(),
            phrases: ["Hand off to \(.applicationName)", "Give \(.applicationName) a task"],
            shortTitle: "Hand Off",
            systemImageName: "arrowshape.turn.up.right"
        )
        AppShortcut(
            intent: StartTimerIntent(),
            phrases: ["Start a \(.applicationName) timer", "Set a timer on \(.applicationName)"],
            shortTitle: "Start Timer",
            systemImageName: "timer"
        )
        AppShortcut(
            intent: TalkToPendantIntent(),
            phrases: ["Talk to \(.applicationName)", "Open \(.applicationName) Ask"],
            shortTitle: "Talk to Pendant",
            systemImageName: "mic.circle"
        )
    }
}
