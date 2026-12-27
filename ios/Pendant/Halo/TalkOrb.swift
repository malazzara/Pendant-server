import SwiftUI

/// Where the orb can sit: in the middle of Today's ring, or small in the dock.
enum OrbSlot: Hashable { case ring, dock }

struct OrbSlotKey: PreferenceKey {
    static let defaultValue: [OrbSlot: Anchor<CGRect>] = [:]
    static func reduce(value: inout [OrbSlot: Anchor<CGRect>], nextValue: () -> [OrbSlot: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

extension View {
    /// Marks this view's frame as a place for the orb.
    func orbSlot(_ slot: OrbSlot) -> some View {
        anchorPreference(key: OrbSlotKey.self, value: .bounds) { [slot: $0] }
    }
}

/// The one talk button. It's a single view that moves between slots, so holding it in the dock
/// carries on listening while it glides up to the ring.
/// Hold and let go to send, or tap and talk. Tap while it thinks or speaks to stop.
struct TalkOrb: View {
    let talk: AskModel
    let slot: OrbSlot
    let frame: CGRect
    let willTalk: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // Where the finger went down. Resets by itself when the touch ends or the system cancels
    // it, so a press is never lost.
    @GestureState private var touch: CGPoint?
    @State private var origin = UnitPoint.center

    var body: some View {
        HaloOrb(stage: talk.stage, origin: origin, isLarge: slot == .ring) { talk.micLevel }
            .scaleEffect(max(0.01, frame.width / HaloOrb.size))
            .frame(width: frame.width, height: frame.height)
            .contentShape(.interaction, Circle())
            .gesture(DragGesture(minimumDistance: 0).updating($touch) { value, start, _ in start = value.startLocation })
            .onChange(of: touch) { old, new in
                if let new, old == nil { press(at: new) } else if new == nil { talk.stopListening(app: app) }
            }
            .position(x: frame.midX, y: frame.midY)
            .animation(reduceMotion ? nil : .spring(duration: 0.45, bounce: 0.18), value: frame)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Talk to Pendant")
            .accessibilityValue(talk.stage.title)
            .accessibilityHint(talk.stage.isBusy ? (talk.stage == .listening ? "Sends what you said." : "Stops the answer.")
                                                 : "Starts listening. It sends when you stop talking.")
            .accessibilityAddTraits([.isButton, .startsMediaSession])
            .accessibilityAction { activate() }
    }

    private func press(at point: CGPoint) {
        origin = UnitPoint(x: point.x / max(1, frame.width), y: point.y / max(1, frame.height))
        switch talk.stage {
        case .thinking, .speaking:
            Haptics.tap()
            talk.stop()
        case .listening:
            break   // hands-free: letting go sends it
        case .off, .done:
            willTalk()
            Task { await talk.startListening(app: app) }
        }
    }

    /// VoiceOver can't hold, so it toggles instead.
    private func activate() {
        switch talk.stage {
        case .thinking, .speaking: talk.stop()
        case .listening: talk.stopListening(app: app)
        case .off, .done:
            origin = .center
            willTalk()
            Task { await talk.startListening(app: app, handsFree: true) }
        }
    }
}
