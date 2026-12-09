import Foundation

@MainActor
@Observable
final class SettingsModel {
    private(set) var settings: [String: SettingValue] = [:]
    private(set) var status: AppStatus?
    /// Unsaved edits. A key is present only if it changed; "" clears the setting.
    var drafts: [String: String] = [:]
    private(set) var saving = false
    var error: String?

    var isDirty: Bool { !drafts.isEmpty }

    /// Sections and their keys, in the order the spec lists them.
    static let groups: [(title: String, keys: [String])] = [
        ("Calendar", ["CALENDAR_ICS_URLS"]),
        ("Email", ["EMAIL_ADDRESS", "EMAIL_APP_PASSWORD", "EMAIL_IMAP_HOST"]),
        ("Voice", ["ELEVENLABS_API_KEY", "ELEVENLABS_VOICE_ID"]),
        ("Hearing", ["DEEPGRAM_API_KEY"]),
        ("Morning briefing", ["BRIEFING_TIME"]),
        ("Assistant", ["ANTHROPIC_MODEL", "OWNER_LOCATION", "OWNER_LATLON"]),
        ("Push", ["APNS_KEY_ID", "APNS_TEAM_ID", "APNS_BUNDLE_ID"]),
    ]

    /// Settings the server has that aren't in a group above (newer server); shown under "Other".
    var otherKeys: [String] {
        let known = Set(Self.groups.flatMap(\.keys))
        return settings.keys.filter { !known.contains($0) }.sorted()
    }

    func load(app: AppModel) async {
        let api = app.api
        do {
            async let s = api.settings()
            async let st = api.status()
            let (settings, status) = try await (s, st)
            self.settings = settings
            self.status = status
            error = nil
        } catch {
            self.error = app.message(for: error)
        }
    }

    /// The value shown in a field: the draft if edited, else the server value.
    func current(_ key: String) -> String {
        drafts[key] ?? settings[key]?.value ?? ""
    }

    func set(_ key: String, _ value: String) {
        let original = settings[key]?.isSecret == true ? nil : (settings[key]?.value ?? "")
        if value == original { drafts[key] = nil } else { drafts[key] = value }
    }

    func save(app: AppModel) async -> Bool {
        guard isDirty else { return true }
        saving = true
        defer { saving = false }
        do {
            settings = try await app.api.updateSettings(drafts)
            drafts = [:]
            status = try? await app.api.status()
            error = nil
            return true
        } catch {
            self.error = app.message(for: error)
            return false
        }
    }
}
