import Foundation

/// Sample data for SwiftUI previews and the simulator demo (launch with `-demo`). No network.
actor DemoAPI: PendantAPI {
    private var alarmList: [Alarm]
    private var inboxItems: [InboxItem]
    private var facts: [String]
    private var settingsStore: [String: SettingValue]

    /// Launch with `-demo -attention` for a very full day and a pendant that needs something.
    private let attention = ProcessInfo.processInfo.arguments.contains("-attention")

    init() {
        let now = Date.now.timeIntervalSince1970
        alarmList = [
            Alarm(id: "a1", at: now + 9 * 60 + 12, label: "Pizza out of the oven", kind: "timer"),
            Alarm(id: "a4", at: now + 31 * 60 + 41, label: "Move the laundry", kind: "timer"),
            Alarm(id: "a2", at: now + 72 * 60, label: "Call the produce supplier", kind: "reminder"),
            Alarm(id: "a5", at: now + 222 * 60, label: "Put in the dough order", kind: "reminder"),
            Alarm(id: "a6", at: now + 432 * 60, label: "Take the bins out", kind: "reminder"),
            Alarm(id: "a3", at: now + 26 * 3600, label: "Dough order for the weekend", kind: "reminder"),
        ]
        if attention {
            alarmList += (1...7).map {
                Alarm(id: "b\($0)", at: now + Double($0) * 5000, label: "Reminder \($0)", kind: "reminder")
            }
            alarmList.sort { $0.at < $1.at }
        }
        inboxItems = [
            InboxItem(id: "i1", title: "Good morning", text: "It's 41° and clear in Jacksonville, high of 58. You have two things on the calendar: the health inspector at 10, and a call with the accountant at 2. Three new emails, one from the landlord about the lease renewal.", t: now - 2 * 3600, read: false, kind: "briefing"),
            InboxItem(id: "i2", title: "Done: Compare cheese suppliers", text: "I compared three mozzarella suppliers within 50 miles. Carolina Dairy is cheapest per pound at $3.42 with free delivery over $200; Atlantic Foods is $3.65 but delivers daily. Details are in your notes under Suppliers.", t: now - 40 * 60, read: false, kind: "job"),
            InboxItem(id: "i3", title: "Done: Draft holiday hours post", text: "Here's a draft: \"We're open our regular hours through Christmas Eve, closing at 4. Closed Christmas Day.\"", t: now - 26 * 3600, read: true, kind: "job"),
        ]
        facts = [
            "Owns Michelangelo's Pizza in Jacksonville, NC",
            "Prefers short answers in the morning",
            "Dough order goes in every Thursday",
            "Allergic to shellfish",
            "Closed on Mondays",
            "Oven runs at 550 degrees",
            "Buys produce from two suppliers",
            "Likes reminders ten minutes early",
        ]
        settingsStore = [
            "CALENDAR_ICS_URLS": SettingValue(kind: "secret", set: true, value: nil),
            "EMAIL_ADDRESS": SettingValue(kind: "text", set: true, value: "owner@example.com"),
            "EMAIL_APP_PASSWORD": SettingValue(kind: "secret", set: true, value: nil),
            "EMAIL_IMAP_HOST": SettingValue(kind: "text", set: true, value: "imap.gmail.com"),
            "ELEVENLABS_API_KEY": SettingValue(kind: "secret", set: false, value: nil),
            "ELEVENLABS_VOICE_ID": SettingValue(kind: "text", set: false, value: ""),
            "DEEPGRAM_API_KEY": SettingValue(kind: "secret", set: true, value: nil),
            "BRIEFING_TIME": SettingValue(kind: "time", set: true, value: "07:00"),
            "ANTHROPIC_MODEL": SettingValue(kind: "choice:claude-haiku-5-5|claude-sonnet-5-5", set: true, value: "claude-haiku-5-5"),
            "OWNER_LOCATION": SettingValue(kind: "text", set: true, value: "Jacksonville, North Carolina"),
            "OWNER_LATLON": SettingValue(kind: "text", set: true, value: "34.7541,-77.4302"),
            "APNS_KEY_ID": SettingValue(kind: "text", set: false, value: ""),
            "APNS_TEAM_ID": SettingValue(kind: "text", set: false, value: ""),
            "APNS_BUNDLE_ID": SettingValue(kind: "text", set: true, value: "com.lazzara.pendant"),
        ]
    }

    private func pause(_ seconds: Double = 0.3) async { try? await Task.sleep(for: .seconds(seconds)) }

    func health() async throws {}

    func status() async throws -> AppStatus {
        AppStatus(pendant: PendantStatus(seen: Date.now.timeIntervalSince1970 - 130, fw: "2026-12-07.2",
                                         battery: attention ? 9 : 72, charging: false, away: false, rssi: -58),
                  latestFirmware: "2026-12-07.2",
                  connections: Connections(calendar: true, email: true, premiumVoice: false, instantTranscription: true),
                  push: false, jobs: ["Research POS systems"], unread: inboxItems.filter { !$0.isRead }.count)
    }

    func inbox() async throws -> InboxResponse { InboxResponse(items: inboxItems, jobs: ["Research POS systems"]) }

    func findPendant() async throws {
        try await Task.sleep(for: .milliseconds(400))
    }

    func markRead(_ id: String) async throws {
        if let i = inboxItems.firstIndex(where: { $0.id == id }) { inboxItems[i].read = true }
    }

    func alarms() async throws -> [Alarm] { alarmList }

    func addTimer(seconds: Int, label: String) async throws -> [Alarm] {
        alarmList.append(Alarm(id: UUID().uuidString, at: Date.now.timeIntervalSince1970 + Double(seconds),
                               label: label.isEmpty ? "Timer" : label, kind: "timer"))
        alarmList.sort { $0.at < $1.at }
        return alarmList
    }

    func addReminder(when: String, label: String) async throws -> [Alarm] {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        let at = f.date(from: when)?.timeIntervalSince1970 ?? Date.now.timeIntervalSince1970
        alarmList.append(Alarm(id: UUID().uuidString, at: at, label: label, kind: "reminder"))
        alarmList.sort { $0.at < $1.at }
        return alarmList
    }

    func deleteAlarm(_ id: String) async throws -> [Alarm] {
        alarmList.removeAll { $0.id == id }
        return alarmList
    }

    func chat(_ text: String) async throws -> String {
        await pause(1.5)
        return "This is the demo, so I can't really look that up. Paired with your server, I'd answer with the same memory and tools as the pendant."
    }

    func handoff(task: String, title: String) async throws -> String {
        await pause()
        return "On it. I'll let you know when \"\(title)\" is done."
    }

    func memory() async throws -> [String] { facts }
    func saveMemory(_ new: [String]) async throws -> [String] { facts = new; return facts }

    func notes() async throws -> [Note] {
        [Note(text: "Carolina Dairy: $3.42/lb, free delivery over $200", meta: "Suppliers"),
         Note(text: "Atlantic Foods delivers daily, $3.65/lb", meta: "Suppliers"),
         Note(text: "Try a white pie special in January", meta: "Menu ideas"),
         Note(text: "Hot honey on the pepperoni sold well", meta: "Menu ideas"),
         Note(text: "Lease renewal due March 1", meta: "Building")]
    }

    func history(limit: Int) async throws -> [Exchange] {
        let now = Date.now.timeIntervalSince1970
        return [Exchange(q: "What's the weather tomorrow?", a: "Sunny and 55 in Jacksonville, light wind from the west.", t: now - 3600),
                Exchange(q: "Set a timer for ten minutes for the pizza", a: "Timer set for 10 minutes.", t: now - 5400),
                Exchange(q: "When is the dough order due?", a: "Every Thursday. The next one is in two days.", t: now - 86_400)]
    }

    func settings() async throws -> [String: SettingValue] { settingsStore }

    func updateSettings(_ changes: [String: String]) async throws -> [String: SettingValue] {
        await pause()
        for (k, v) in changes {
            guard var s = settingsStore[k] else { continue }
            s.set = !v.isEmpty
            if !s.isSecret { s.value = v }
            settingsStore[k] = s
        }
        return settingsStore
    }

    func registerPush(token: String, sandbox: Bool, name: String) async throws -> Bool { false }

    /// Words only (the demo has no voice): a short tone stands in for each spoken sentence.
    nonisolated func talk(audio: AsyncStream<Data>) async throws -> AsyncThrowingStream<TalkFrame, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var bytes = 0
                for await chunk in audio { bytes += chunk.count }
                let seconds = Double(bytes) / 32_000
                try? await Task.sleep(for: .seconds(0.8))
                continuation.yield(.transcript(seconds < 0.4 ? "" : "How much dough do I need for Saturday?"))
                try? await Task.sleep(for: .seconds(1.2))
                for s in ["This is the demo, so I'm guessing.",
                          "Last Saturday you sold about 140 larges, so plan on roughly 190 pounds of dough."] {
                    if Task.isCancelled { break }
                    continuation.yield(.sentence(s))
                    continuation.yield(.audio(Self.tone(seconds: 1.4)))
                    try? await Task.sleep(for: .seconds(1.4))
                }
                continuation.yield(.done)
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// A quiet, soft 220 Hz hum in the server's format (16 kHz mono 16-bit).
    private static func tone(seconds: Double) -> Data {
        let n = Int(16_000 * seconds)
        var samples = [Int16](repeating: 0, count: n)
        for i in 0..<n {
            let fade = min(1, Double(min(i, n - i)) / 1600)
            samples[i] = Int16(1200 * fade * sin(2 * .pi * 220 * Double(i) / 16_000))
        }
        return samples.withUnsafeBufferPointer { Data(buffer: $0) }
    }
}
