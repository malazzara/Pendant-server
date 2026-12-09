import Foundation

// Shapes returned by the server (docs/APP_SPEC.md > Server API).

struct AppStatus: Decodable, Sendable {
    var pendant: PendantStatus?
    var latestFirmware: String?
    var connections: Connections
    var push: Bool
    var jobs: [String]
    var unread: Int

    enum CodingKeys: String, CodingKey {
        case pendant, connections, push, jobs, unread
        case latestFirmware = "latest_firmware"
    }
}

struct PendantStatus: Decodable, Sendable {
    var seen: Double
    var fw: String
    var battery: Int
    var charging: Bool
    var away: Bool
    var rssi: Int
    /// Linked to the phone over Bluetooth (Wi-Fi off). Missing from older servers.
    var ble: Bool?

    var seenDate: Date { Date(timeIntervalSince1970: seen) }
    /// It checks in every 10 minutes when idle.
    func isOnline(now: Date = .now) -> Bool { now.timeIntervalSince(seenDate) < 12 * 60 }
}

struct Connections: Decodable, Sendable {
    var calendar: Bool?
    var email: Bool?
    var premiumVoice: Bool?
    var instantTranscription: Bool?

    enum CodingKeys: String, CodingKey {
        case calendar, email
        case premiumVoice = "premium_voice"
        case instantTranscription = "instant_transcription"
    }
}

struct InboxItem: Decodable, Sendable, Identifiable, Hashable {
    var id: String
    var title: String
    var text: String
    var t: Double
    var read: Bool?
    var kind: String?

    var date: Date { Date(timeIntervalSince1970: t) }
    var isBriefing: Bool { kind == "briefing" }
    var isRead: Bool { read ?? false }
}

struct InboxResponse: Decodable, Sendable {
    var items: [InboxItem]
    var jobs: [String]
}

struct Alarm: Decodable, Sendable, Identifiable, Hashable {
    var id: String
    var at: Double
    var label: String
    var kind: String

    var date: Date { Date(timeIntervalSince1970: at) }
    var isTimer: Bool { kind == "timer" }
}

struct AlarmsResponse: Decodable, Sendable {
    var items: [Alarm]
}

struct FactsBody: Codable, Sendable {
    var facts: [String]
}

struct Note: Decodable, Sendable, Hashable {
    var text: String
    var meta: String
}

struct NotesResponse: Decodable, Sendable {
    var items: [Note]
}

struct Exchange: Decodable, Sendable, Hashable {
    var q: String
    var a: String
    var t: Double
    var date: Date { Date(timeIntervalSince1970: t) }
}

struct HistoryResponse: Decodable, Sendable {
    var items: [Exchange]
}

/// One editable server setting.
struct SettingValue: Decodable, Sendable, Equatable {
    var kind: String          // text | secret | time | choice:a|b
    var set: Bool
    var value: String?

    var isSecret: Bool { kind == "secret" }
    var choices: [String] {
        guard kind.hasPrefix("choice:") else { return [] }
        return kind.dropFirst("choice:".count).split(separator: "|").map(String.init)
    }
}

struct AnswerResponse: Decodable, Sendable { var answer: String }
struct MessageResponse: Decodable, Sendable { var message: String }
struct RegisterResponse: Decodable, Sendable {
    var ok: Bool
    var pushReady: Bool?
    enum CodingKeys: String, CodingKey { case ok; case pushReady = "push_ready" }
}
