import Accessibility
import Foundation

struct ChatMessage: Identifiable, Hashable, Sendable {
    enum Role: Sendable { case me, assistant, system }
    let id = UUID()
    let role: Role
    var text: String
}

/// The exchange on Today right now: what you asked, and what came back.
struct TalkTurn: Identifiable, Equatable, Sendable {
    let id = UUID()
    var question = ""
    var answer = ""
    /// Something to say instead of an answer: a hand-off started, or what went wrong.
    var notice = ""
}

/// Talking and typing to the assistant. One for the whole app, so Today, the small orb and the
/// chat history all show the same conversation.
@MainActor
@Observable
final class AskModel {
    var draft = ""
    private(set) var messages: [ChatMessage] = []
    private(set) var isWaiting = false
    private(set) var turn: TalkTurn?
    private var sendTask: Task<Void, Never>?

    var canSend: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && stage != .thinking }

    var stage: TalkStage {
        switch voice {
        case .listening: .listening
        case .thinking: .thinking
        case .speaking: .speaking
        case .off: isWaiting ? .thinking : (turn == nil ? .off : .done)
        }
    }

    /// 2–4 words from the text, for the hand-off title.
    var suggestedTitle: String {
        let words = draft.split(whereSeparator: \.isWhitespace).prefix(4)
        return words.joined(separator: " ").trimmingCharacters(in: .punctuationCharacters).capitalizedFirst
    }

    init(messages: [ChatMessage] = []) { self.messages = messages }

    // MARK: typing

    func send(app: AppModel) {
        guard let text = takeDraft() else { return }
        sendTask = Task {
            do {
                let answer = try await app.api.chat(text)
                guard !Task.isCancelled else { return }
                messages.append(ChatMessage(role: .assistant, text: answer))
                turn?.answer = answer
                Haptics.answer()
                AccessibilityNotification.Announcement(answer).post()
            } catch {
                guard !Task.isCancelled else { return }
                if let msg = app.message(for: error) { note(msg) }
            }
            isWaiting = false
            sendTask = nil
        }
    }

    func handOff(title: String, app: AppModel) async {
        guard let task = takeDraft() else { return }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            note(try await app.api.handoff(task: task, title: name.isEmpty ? "Your task" : name))
            Haptics.answer()
            app.refreshToken += 1   // Today shows it under Working
        } catch {
            if let msg = app.message(for: error) { note(msg) }
        }
        isWaiting = false
    }

    private func takeDraft() -> String? {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isWaiting else { return nil }
        interrupt()
        draft = ""
        messages.append(ChatMessage(role: .me, text: text))
        turn = TalkTurn(question: text)
        isWaiting = true
        return text
    }

    func clear() {
        messages.removeAll()
        if stage == .done { turn = nil }
    }

    /// Done with this answer: back to the day.
    func closeTurn() {
        stop()
        turn = nil
    }

    /// A line from the app itself, in the history and on Today.
    private func note(_ text: String) {
        messages.append(ChatMessage(role: .system, text: text))
        if turn == nil { turn = TalkTurn() }
        turn?.notice = text
    }

    // MARK: voice (hold to talk, like the pendant)

    enum VoicePhase: Sendable { case off, listening, thinking, speaking }

    private(set) var voice: VoicePhase = .off {
        didSet { if voice != oldValue { scheduleAudioRelease() } }
    }
    private var audio: VoiceAudio?
    private var releaseTask: Task<Void, Never>?
    private var talkTask: Task<Void, Never>?
    private var listenStarted = Date.distantPast
    private var upload: AsyncStream<Data>.Continuation?

    /// Mic loudness while listening, 0...1.
    var micLevel: Float { audio?.level ?? 0 }

    /// Tapped rather than held: it keeps listening and sends by itself when you stop talking.
    private(set) var handsFree = false
    private var starting = false        // waiting on the microphone permission or the audio setup
    private var releasedEarly = false   // the finger came up while it was still starting
    private var autoStop: Task<Void, Never>?

    /// Hold the orb: listens until you let go. A quick tap (or `handsFree`, e.g. from the
    /// Action Button) listens until you stop talking.
    func startListening(app: AppModel, handsFree: Bool = false) async {
        guard voice == .off || voice == .speaking, !starting, !isWaiting else { return }
        interrupt()
        starting = true
        releasedEarly = false
        defer { starting = false }
        let allowed = fakeMicAllowed(app) ? true : await VoiceAudio.microphoneAllowed()
        guard allowed else {
            turn = nil
            note("Pendant needs the microphone to hear you. Turn it on in Settings > Pendant.")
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
            turn = TalkTurn()
            voice = .listening
            Haptics.tap()
            // Start sending now: the server hears it while you talk, so the answer is quicker.
            talkTask = Task { await self.talk(audio: stream, app: app) }
            if handsFree || releasedEarly { listenHandsFree(app: app) }
        } catch {
            upload.finish()
            turn = nil
            note((error as? LocalizedError)?.errorDescription ?? "The microphone isn't available.")
        }
    }

    /// The finger came off the orb.
    func stopListening(app: AppModel) {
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
            note("Hold the orb while you talk, or tap it and talk.")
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
                    self.note("I didn't hear anything. Hold the orb while you talk, or tap it and talk.")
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

    /// Stops listening, thinking or speaking, and keeps whatever has been answered so far.
    func stop() {
        if let sendTask {
            sendTask.cancel()
            self.sendTask = nil
            isWaiting = false
        }
        interrupt()
        if !isWaiting, let turn, turn.answer.isEmpty, turn.notice.isEmpty { self.turn = nil }
    }

    /// Stops the voice side right away (the server stops too).
    private func interrupt() {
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

    /// Lets go of the mic and speaker, e.g. when the app goes to the background.
    func endVoice() {
        if voice != .off { stop() }
        releaseTask?.cancel()
        audio?.shutDown()
    }

    /// The audio stays warm for a moment, so a follow-up starts instantly, then other apps get
    /// it back (and the orange microphone dot goes away).
    private func scheduleAudioRelease() {
        releaseTask?.cancel()
        guard voice == .off, audio != nil else { return }
        releaseTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, let self, self.voice == .off, !self.starting else { return }
            self.audio?.shutDown()
        }
    }

    private func talk(audio stream: AsyncStream<Data>, app: AppModel) async {
        var answerIndex: Int?
        do {
            for try await frame in try await app.api.talk(audio: stream) {
                guard !Task.isCancelled else { return }
                switch frame {
                case .transcript(let text):
                    let heard = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    messages.append(ChatMessage(role: .me, text: heard.isEmpty ? "…" : heard))
                    turn?.question = heard
                case .sentence(let text):
                    if let i = answerIndex, messages.indices.contains(i) {
                        messages[i].text += " " + text
                        turn?.answer += " " + text
                    } else {
                        messages.append(ChatMessage(role: .assistant, text: text))
                        answerIndex = messages.count - 1
                        turn?.answer = text
                        Haptics.answer()
                    }
                case .audio(let pcm):
                    audio?.play(pcm: pcm)
                    if voice == .thinking { voice = .speaking }
                case .error(let text):
                    note(text)
                case .done:
                    break
                }
            }
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            if let msg = app.message(for: error) { note(msg) }
        }
        guard !Task.isCancelled else { return }
        if let turn, turn.answer.isEmpty, turn.notice.isEmpty { note("No answer came back. Try again.") }
        if let audio, audio.isPlaying {
            voice = .speaking
            audio.whenIdle { [weak self] in self?.finishedSpeaking() }
        } else {
            if voice == .listening {   // the connection dropped while you were still talking
                audio?.stopRecording()
                upload?.finish()
                upload = nil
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
