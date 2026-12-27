import SwiftUI

/// Under the orb while you talk: what it's doing and how to stop it, then what you can do with
/// the answer.
struct TalkFooter: View {
    let talk: AskModel
    @Environment(AppModel.self) private var app

    var body: some View {
        Group {
            if talk.stage == .done {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { actions }
                    VStack(spacing: 10) { actions }
                }
                // Wait for the label to go first, so they never overlap.
                .transition(.opacity.animation(.easeOut(duration: 0.2).delay(0.15)))
            } else {
                VStack(spacing: 2) {
                    Text(talk.stage.title).font(.headline).foregroundStyle(Color.pText)
                    Text(hint).font(.subheadline).foregroundStyle(Color.pTertiary)
                }
                .accessibilityElement(children: .combine)
                .transition(.opacity.animation(.easeOut(duration: 0.12)))
            }
        }
        .buttonStyle(.pill)
        .padding(.top, 14)
        .padding(.horizontal, 24)
        .animation(.easeInOut(duration: 0.25), value: talk.stage)
    }

    @ViewBuilder private var actions: some View {
        if let turn = talk.turn, !turn.answer.isEmpty {
            Button("Remind me") {
                app.sheet = .newAlarm(AlarmDraft(isReminder: true, label: turn.question))
            }
        }
        Button("Chat") { app.sheet = .chat }
            .accessibilityHint("Shows the whole conversation.")
        Button("Done") {
            Haptics.tap()
            talk.closeTurn()
        }
    }

    private var hint: String {
        guard talk.stage == .listening else { return "Tap to stop" }
        return talk.handsFree ? "Sends when you stop talking" : "Let go to send"
    }
}
