import Foundation

struct ChatMessage: Identifiable, Hashable, Sendable {
    enum Role: Sendable { case me, assistant, system }
    let id = UUID()
    let role: Role
    var text: String
}

@MainActor
@Observable
final class AskModel {
    var draft = ""
    private(set) var messages: [ChatMessage] = []
    private(set) var isWaiting = false

    var canSend: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isWaiting }

    /// 2–4 words from the text, for the hand-off title.
    var suggestedTitle: String {
        let words = draft.split(whereSeparator: \.isWhitespace).prefix(4)
        return words.joined(separator: " ").trimmingCharacters(in: .punctuationCharacters).capitalizedFirst
    }

    init(messages: [ChatMessage] = []) { self.messages = messages }

    func send(app: AppModel) async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft = ""
        messages.append(ChatMessage(role: .me, text: text))
        isWaiting = true
        defer { isWaiting = false }
        do {
            let answer = try await app.api.chat(text)
            messages.append(ChatMessage(role: .assistant, text: answer))
        } catch {
            if let msg = app.message(for: error) { messages.append(ChatMessage(role: .system, text: msg)) }
        }
    }

    func handOff(title: String, app: AppModel) async {
        let task = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !task.isEmpty else { return }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = ""
        messages.append(ChatMessage(role: .me, text: task))
        isWaiting = true
        defer { isWaiting = false }
        do {
            let reply = try await app.api.handoff(task: task, title: name.isEmpty ? "Your task" : name)
            messages.append(ChatMessage(role: .system, text: reply))
        } catch {
            if let msg = app.message(for: error) { messages.append(ChatMessage(role: .system, text: msg)) }
        }
    }

    func clear() { messages.removeAll() }

    // MARK: voice (hold to talk, like the pendant)

    enum VoicePhase: Sendable { case off, listening, thinking, speaking }

    private(set) var voice: VoicePhase = .off
    private var audio: VoiceAudio?
    private var talkTask: Task<Void, Never>?
    private var listenStarted = Date.distantPast
    private var holding = false   // the finger is still on the mic
    private var upload: AsyncStream<Data>.Continuation?

    /// Mic loudness while listening, 0...1.
    var micLevel: Float { audio?.level ?? 0 }

    /// Tapped rather than held: it keeps listening and sends by itself when you stop talking.
    private(set) var handsFree = false
    private var starting = false        // waiting on the microphone permission or the audio setup
    private var releasedEarly = false   // the finger came up while it was still starting
    private var autoStop: Task<Void, Never>?

    /// Hold the mic: listens until you let go. A quick tap (or `handsFree`, e.g. from the
    /// Action Button) listens until you stop talking.
    func startListening(app: AppModel, handsFree: Bool = false) async {
        guard voice == .off || voice == .speaking, !starting else { return }
        interrupt()
        starting = true
        releasedEarly = false
        holding = !handsFree
        defer { starting = false }
        let allowed = fakeMicAllowed(app) ? true : await VoiceAudio.microphoneAllowed()
        guard allowed else {
            holding = false
            messages.append(ChatMessage(role: .system, text: "Pendant needs the microphone to hear you. Turn it on in Settings > Pendant."))
            return
        }
        #if targetEnvironment(simulator)
        let fake = app.isDemo
        #else
        let fake = false
        #endif
        let audio = self.audio ?? VoiceAudio(fakeMic: fake)
        self.audio = audio
        let (stream, upload) = AsyncStream.makeStream(of: Data.self)
        do {
            try audio.startRecording { upload.yield($0) }
            self.upload = upload
            listenStarted = .now
            voice = .listening
            Haptics.tap()
            // Start sending now: the server hears it while you talk, so the answer is quicker.
            talkTask = Task { await self.talk(audio: stream, app: app) }
            if handsFree || releasedEarly { listenHandsFree(app: app) }
        } catch {
            upload.finish()
            messages.append(ChatMessage(role: .system, text: (error as? LocalizedError)?.errorDescription ?? "The microphone isn't available."))
        }
    }

    /// The finger came off the mic.
    func stopListening(app: AppModel) {
        holding = false
        if starting { releasedEarly = true; return }   // a quick tap: listen hands-free
        guard voice == .listening else { return }
        if !handsFree && Date.now.timeIntervalSince(listenStarted) < 0.35 {
            listenHandsFree(app: app)   // a quick tap: keep listening until you stop talking
            return
        }
        sendVoice(app: app)   // let go after holding, or a second tap while hands-free
    }

    /// Stops recording and lets the server answer.
    private func sendVoice(app: AppModel) {
        guard voice == .listening, let audio else { return }
        autoStop?.cancel()
        autoStop = nil
        handsFree = false
        let bytes = audio.stopRecording()
        guard bytes > 16_000 / 2 else {   // under a quarter second of sound
            interrupt()
            messages.append(ChatMessage(role: .system, text: "Tap the mic and talk, or hold it while you talk."))
            return
        }
        upload?.finish()   // ends the upload; the server answers
        upload = nil
        voice = .thinking
        Haptics.tap()
    }

    /// Sends once you've talked and then gone quiet for a moment.
    private func listenHandsFree(app: AppModel) {
        handsFree = true
        autoStop?.cancel()
        autoStop = Task { @MainActor [weak self] in
            let began = Date.now
            var heard = false
            var quietSince: Date?
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(80))
                guard let self, self.voice == .listening, self.handsFree else { return }
                let now = Date.now, level = self.micLevel
                if level > 0.12 { heard = true; quietSince = nil }
                else if level < 0.07 { quietSince = quietSince ?? now }
                if heard, let q = quietSince, now.timeIntervalSince(q) > 1.2 { self.sendVoice(app: app); return }
                if !heard, now.timeIntervalSince(began) > 8 {
                    self.interrupt()
                    self.messages.append(ChatMessage(role: .system, text: "I didn't hear anything. Tap the mic and talk, or hold it."))
                    return
                }
                if now.timeIntervalSince(began) > 30 { self.sendVoice(app: app); return }   // like the pendant's limit
            }
        }
    }

    private func fakeMicAllowed(_ app: AppModel) -> Bool {
        #if targetEnvironment(simulator)
        app.isDemo
        #else
        false
        #endif
    }

    /// Stops listening or speaking right away (the server stops too).
    func interrupt() {
        talkTask?.cancel()
        talkTask = nil
        autoStop?.cancel()
        autoStop = nil
        handsFree = false
        if voice == .listening { audio?.stopRecording() }
        upload?.finish()
        upload = nil
        audio?.stopPlayback()
        voice = .off
    }

    /// Lets go of the mic and speaker, e.g. when leaving the tab.
    func endVoice() {
        interrupt()
        audio?.shutDown()
    }

    private func talk(audio stream: AsyncStream<Data>, app: AppModel) async {
        var answerIndex: Int?
        do {
            for try await frame in try await app.api.talk(audio: stream) {
                switch frame {
                case .transcript(let text):
                    let heard = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    messages.append(ChatMessage(role: .me, text: heard.isEmpty ? "…" : heard))
                case .sentence(let text):
                    if let i = answerIndex, messages.indices.contains(i) {
                        messages[i].text += " " + text
                    } else {
                        messages.append(ChatMessage(role: .assistant, text: text))
                        answerIndex = messages.count - 1
                    }
                case .audio(let pcm):
                    audio?.play(pcm: pcm)
                    if voice == .thinking { voice = .speaking }
                case .error(let text):
                    messages.append(ChatMessage(role: .system, text: text))
                case .done:
                    break
                }
            }
        } catch is CancellationError {
            return
        } catch {
            if let msg = app.message(for: error) { messages.append(ChatMessage(role: .system, text: msg)) }
        }
        guard !Task.isCancelled else { return }
        if let audio, audio.isPlaying {
            voice = .speaking
            audio.whenIdle { [weak self] in self?.finishedSpeaking() }
        } else {
            if voice == .listening {   // the connection dropped while you were still talking
                audio?.stopRecording()
                upload?.finish()
                upload = nil
                holding = false
            }
            voice = .off
        }
    }

    private func finishedSpeaking() {
        if voice == .speaking { voice = .off }
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
