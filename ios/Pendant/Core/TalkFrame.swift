import Foundation

/// One piece of a spoken answer from `POST /v1/talk`, the same stream the pendant plays.
/// On the wire: 1 ASCII byte (the kind), a 3-byte little-endian length, then the payload.
enum TalkFrame: Sendable, Equatable {
    case transcript(String)   // T: what it heard
    case sentence(String)     // S: the next sentence of the answer, as text
    case audio(Data)          // A: 16 kHz mono 16-bit PCM for that sentence
    case error(String)        // E
    case done                 // D
}

/// Turns the server's bytes into frames, whatever sizes the bytes arrive in.
struct TalkFrameParser {
    private var buffer = Data()
    private var needed = 4

    private var frameLength: Int {
        let i = buffer.startIndex
        return Int(buffer[i + 1]) | Int(buffer[i + 2]) << 8 | Int(buffer[i + 3]) << 16
    }

    mutating func feed(_ bytes: some Sequence<UInt8>) -> [TalkFrame] {
        buffer.append(contentsOf: bytes)
        if buffer.count < needed { return [] }   // cheap path while a frame is still arriving
        var frames: [TalkFrame] = []
        defer { needed = buffer.count >= 4 ? 4 + frameLength : 4 }
        while buffer.count >= 4 {
            let start = buffer.startIndex
            let length = frameLength
            guard buffer.count >= 4 + length else { break }
            let kind = buffer[start]
            let payload = Data(buffer[(start + 4)..<(start + 4 + length)])
            buffer.removeSubrange(start..<(start + 4 + length))
            let text = String(decoding: payload, as: UTF8.self)
            switch kind {
            case UInt8(ascii: "T"): frames.append(.transcript(text))
            case UInt8(ascii: "S"): frames.append(.sentence(text))
            case UInt8(ascii: "A"): frames.append(.audio(payload))
            case UInt8(ascii: "E"): frames.append(.error(text))
            case UInt8(ascii: "D"): frames.append(.done)
            default: break   // a kind added later on the server: skip it
            }
        }
        return frames
    }
}
