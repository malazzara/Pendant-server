import Foundation

/// Friendly names for server setting keys.
enum SettingLabels {
    private static let titles: [String: String] = [
        "CALENDAR_ICS_URLS": "Calendar links",
        "EMAIL_ADDRESS": "Address",
        "EMAIL_APP_PASSWORD": "App password",
        "EMAIL_IMAP_HOST": "IMAP server",
        "ELEVENLABS_API_KEY": "ElevenLabs key",
        "ELEVENLABS_VOICE_ID": "Voice ID",
        "DEEPGRAM_API_KEY": "Deepgram key",
        "BRIEFING_TIME": "Morning briefing",
        "ANTHROPIC_MODEL": "Model",
        "OWNER_LOCATION": "Location",
        "OWNER_LATLON": "Lat, long",
        "APNS_KEY_ID": "Key ID",
        "APNS_TEAM_ID": "Team ID",
        "APNS_BUNDLE_ID": "Bundle ID",
    ]

    private static let placeholders: [String: String] = [
        "EMAIL_ADDRESS": "you@gmail.com",
        "EMAIL_IMAP_HOST": "imap.gmail.com",
        "ELEVENLABS_VOICE_ID": "Default",
        "OWNER_LOCATION": "Jacksonville, North Carolina",
        "OWNER_LATLON": "34.7541,-77.4302",
        "APNS_BUNDLE_ID": "com.lazzara.pendant",
    ]

    static func title(for key: String) -> String {
        titles[key] ?? key.replacingOccurrences(of: "_", with: " ").capitalized
    }

    static func placeholder(for key: String) -> String { placeholders[key] ?? "Not set" }

    static func choice(_ value: String) -> String {
        switch value {
        case "claude-haiku-5-5": "Fast"
        case "claude-sonnet-5-5": "Smarter"
        default: value
        }
    }
}
