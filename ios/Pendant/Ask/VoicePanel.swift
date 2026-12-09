import SwiftUI

/// The big orb shown while talking by voice: red while it listens (it swells with your voice),
/// amber while it thinks, blue while it speaks. Tap to stop, like the pendant.
struct VoicePanel: View {
    let phase: AskModel.VoicePhase
    var handsFree = false
    let level: () -> Float
    let stop: () -> Void
    var send: () -> Void = {}

    var body: some View {
        VStack(spacing: 6) {
            TimelineView(.animation(minimumInterval: 1 / 30, paused: phase != .listening)) { _ in
                OrbView(state: orbState, size: 96)
                    .scaleEffect(phase == .listening ? 1 + CGFloat(level()) * 0.3 : 1)
                    .animation(.easeOut(duration: 0.12), value: phase == .listening ? level() : 0)
            }
            .frame(height: 130)
            Text(title).font(.headline).foregroundStyle(Color.pText)
            Text(hint).font(.subheadline).foregroundStyle(Color.pTertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture { if phase != .listening { stop() } else if handsFree { send() } }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(phase == .listening ? [] : .isButton)
        .accessibilityHint(phase == .listening ? "" : "Stops the answer")
    }

    private var orbState: OrbState {
        switch phase {
        case .off: .idle
        case .listening: .listening
        case .thinking: .thinking
        case .speaking: .speaking
        }
    }

    private var title: String {
        switch phase {
        case .off: ""
        case .listening: "Listening"
        case .thinking: "Thinking"
        case .speaking: "Speaking"
        }
    }

    private var hint: String {
        guard phase == .listening else { return "Tap to stop" }
        return handsFree ? "Sends when you stop talking" : "Let go to send"
    }
}

#Preview {
    VStack {
        VoicePanel(phase: .listening, level: { 0.4 }, stop: {})
        VoicePanel(phase: .speaking, level: { 0 }, stop: {})
    }
    .pendantBackground().preferredColorScheme(.dark)
}
