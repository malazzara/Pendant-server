import SwiftUI

/// Hold to talk, let go to send: the pendant's gesture, on the phone.
/// While an answer is being spoken it becomes a stop button.
struct MicButton: View {
    let phase: AskModel.VoicePhase
    let press: () -> Void
    let release: () -> Void
    let stop: () -> Void
    // Resets by itself when the touch ends or the system cancels it, so a press is never lost.
    @GestureState private var pressing = false

    var body: some View {
        Group {
            if phase == .thinking || phase == .speaking {
                Button(action: stop) {
                    Image(systemName: "stop.circle.fill").font(.system(size: 34))
                }
                .foregroundStyle(Color.pText)
                .accessibilityLabel("Stop")
            } else {
                Image(systemName: "mic.circle.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(phase == .listening ? Color(hex: 0xFF6A58) : Color.pAccent)
                    .scaleEffect(pressing ? 1.18 : 1)
                    .animation(.spring(duration: 0.25), value: pressing)
                    .gesture(DragGesture(minimumDistance: 0).updating($pressing) { _, down, _ in down = true })
                    .accessibilityLabel("Talk")
                    .accessibilityHint("Starts listening. Activate again to send.")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction {
                        // VoiceOver can't hold, so it toggles instead.
                        if phase == .listening { release() } else { press() }
                    }
            }
        }
        .frame(width: 44, height: 44)
        .onChange(of: pressing) { _, down in down ? press() : release() }
    }
}
