import SwiftUI

/// Where a question is, whether it was spoken or typed.
enum TalkStage: Equatable, Sendable {
    case off, listening, thinking, speaking
    /// The answer (or what went wrong) is on screen, waiting for Done or a follow-up.
    case done

    var isBusy: Bool { self == .listening || self == .thinking || self == .speaking }

    var orb: OrbState {
        switch self {
        case .off: .idle
        case .listening: .listening
        case .thinking: .thinking
        case .speaking, .done: .speaking
        }
    }

    var title: String {
        switch self {
        case .off: ""
        case .listening: "Listening"
        case .thinking: "Thinking"
        case .speaking: "Speaking"
        case .done: "Answer"
        }
    }
}

extension OrbState {
    /// The flat color that goes with each orb, for lines around it.
    var line: Color {
        switch self {
        case .idle: .pTeal
        case .listening: Color(hex: 0xFF6A58)
        case .thinking: .pAmber
        case .speaking: Color(hex: 0x5C97FF)
        }
    }
}
