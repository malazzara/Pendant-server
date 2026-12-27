import AVFoundation
import Synchronization

/// The microphone and speaker for talking from the phone. Records 16 kHz mono 16-bit PCM
/// (what the server expects from the pendant) and plays the reply's PCM as it streams in.
@MainActor
final class VoiceAudio {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let playFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    private var sink: CaptureSink?
    private var scheduled = 0
    private var onIdle: (() -> Void)?
    /// Simulator demo only: the simulator's audio service can hang starting the Mac's mic, so the
    /// demo pretends to record (silence as long as the hold) to show the rest of the flow.
    private let fakeMic: Bool
    private var fakeStart: Date?
    private var fakeSend: (@Sendable (Data) -> Void)?

    init(fakeMic: Bool = false) { self.fakeMic = fakeMic }

    /// Asks for the microphone the first time. False if the person said no.
    static func microphoneAllowed() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: true
        case .denied: false
        default: await AVAudioApplication.requestRecordPermission()
        }
    }

    // MARK: recording

    /// `onAudio` gets each piece of converted audio as it's recorded, on the audio thread.
    func startRecording(onAudio: @escaping @Sendable (Data) -> Void) throws {
        stopPlayback()
        if fakeMic { fakeStart = .now; fakeSend = onAudio; return }
        try activateSession()
        let input = engine.inputNode
        let inFormat = input.outputFormat(forBus: 0)
        let outFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
        guard inFormat.sampleRate > 0, let converter = AVAudioConverter(from: inFormat, to: outFormat) else {
            throw APIError.transport("The microphone isn't available.")
        }
        let sink = CaptureSink(converter: converter, outFormat: outFormat, onAudio: onAudio)
        self.sink = sink
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: inFormat) { buffer, _ in sink.append(buffer) }
        attachPlayerIfNeeded()
        if !engine.isRunning { try engine.start() }
    }

    /// Stops the mic. Returns how many bytes of audio were recorded.
    @discardableResult
    func stopRecording() -> Int {
        if fakeMic {
            defer { fakeStart = nil; fakeSend = nil }
            let silence = Data(count: Int(Date.now.timeIntervalSince(fakeStart ?? .now) * 32_000) / 2 * 2)
            fakeSend?(silence)
            return silence.count
        }
        engine.inputNode.removeTap(onBus: 0)
        defer { sink = nil }
        return sink?.byteCount ?? 0
    }

    /// The mic's current loudness, 0...1, for the listening orb.
    var level: Float {
        if let fakeStart {   // "talks" for 1.6 s, then goes quiet
            let t = Date.now.timeIntervalSince(fakeStart)
            return t < 1.6 ? Float(0.4 + 0.25 * sin(t * 9)) : 0.02
        }
        return sink?.level ?? 0
    }

    // MARK: playback

    /// Queues one piece of the reply's voice.
    func play(pcm: Data) {
        guard !pcm.isEmpty else { return }
        attachPlayerIfNeeded()
        if !engine.isRunning {
            try? activateSession()
            try? engine.start()
        }
        let count = pcm.count / 2
        guard let buffer = AVAudioPCMBuffer(pcmFormat: playFormat, frameCapacity: AVAudioFrameCount(count)) else { return }
        buffer.frameLength = AVAudioFrameCount(count)
        let out = buffer.floatChannelData![0]
        pcm.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            for i in 0..<count { out[i] = Float(Int16(littleEndian: samples[i])) / 32_768 }
        }
        scheduled += 1
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in self?.finishedOne() }
        }
        if !player.isPlaying { player.play() }
    }

    /// Calls `done` once everything queued has been heard (right away if nothing is queued).
    func whenIdle(_ done: @escaping () -> Void) {
        if scheduled == 0 { done() } else { onIdle = done }
    }

    var isPlaying: Bool { scheduled > 0 }

    func stopPlayback() {
        onIdle = nil
        scheduled = 0
        player.stop()
    }

    /// Lets other audio (music, podcasts) come back when we're done.
    func shutDown() {
        stopPlayback()
        if !fakeMic { engine.inputNode.removeTap(onBus: 0) }
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: private

    private func finishedOne() {
        guard scheduled > 0 else { return }
        scheduled -= 1
        if scheduled == 0, let done = onIdle {
            onIdle = nil
            done()
        }
    }

    private func attachPlayerIfNeeded() {
        guard player.engine == nil else { return }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: playFormat)
    }

    private func activateSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .spokenAudio,
                                options: [.defaultToSpeaker, .allowBluetoothA2DP, .duckOthers])
        // iOS mutes haptics while the mic is on; the orb's ticks should still be felt.
        try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
        try session.setActive(true)
    }
}

/// Collects converted mic audio on the audio thread.
private final class CaptureSink: @unchecked Sendable {
    // The converter is only used from the audio thread's tap; `state` is shared, so it's locked.
    private let converter: AVAudioConverter
    private let outFormat: AVAudioFormat
    private let onAudio: @Sendable (Data) -> Void
    private let state = Mutex((bytes: 0, level: Float(0)))

    init(converter: AVAudioConverter, outFormat: AVAudioFormat, onAudio: @escaping @Sendable (Data) -> Void) {
        self.converter = converter
        self.outFormat = outFormat
        self.onAudio = onAudio
    }

    var level: Float { state.withLock { $0.level } }

    func append(_ buffer: AVAudioPCMBuffer) {
        let ratio = outFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 32)
        guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return }
        nonisolated(unsafe) var given = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, out.frameLength > 0, let samples = out.int16ChannelData?[0] else { return }
        let n = Int(out.frameLength)
        var peak: Int32 = 0
        for i in 0..<n { peak = max(peak, abs(Int32(samples[i]))) }
        let chunk = Data(bytes: samples, count: n * 2)
        let level = min(1, Float(peak) / 12_000)
        state.withLock {
            $0.bytes += chunk.count
            $0.level = $0.level * 0.6 + level * 0.4
        }
        onAudio(chunk)
    }

    var byteCount: Int { state.withLock { $0.bytes } }
}
