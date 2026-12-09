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

    func startListening(app: AppModel) async {
        guard voice == .off || voice == .speaking else { return }
        interrupt()
        holding = true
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
        guard holding else { return }   // let go while the permission question was up
        let (stream, upload) = AsyncStream.makeStream(of: Data.self)
        do {
            try audio.startRecording { upload.yield($0) }
            self.upload = upload
            listenStarted = .now
            voice = .listening
            Haptics.tap()
            // Start sending now: the server hears it while you talk, so the answer is quicker.
            talkTask = Task { await self.talk(audio: stream, app: app) }
        } catch {
            upload.finish()
            messages.append(ChatMessage(role: .system, text: (error as? LocalizedError)?.errorDescription ?? "The microphone isn't available."))
        }
    }

    func stopListening(app: AppModel) {
        holding = false
        guard voice == .listening, let audio else { return }
        let bytes = audio.stopRecording()
        guard Date.now.timeIntervalSince(listenStarted) > 0.35, bytes > 16_000 / 2 else {
            interrupt()
            messages.append(ChatMessage(role: .system, text: "Hold the mic while you talk, then let go."))
            return
        }
        upload?.finish()   // ends the upload; the server answers
        upload = nil
        voice = .thinking
        Haptics.tap()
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
