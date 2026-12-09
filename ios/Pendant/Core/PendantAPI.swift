import Foundation

enum APIError: LocalizedError, Equatable {
    case unauthorized
    case server(status: Int, detail: String)
    case transport(String)
    case badResponse

    var errorDescription: String? {
        switch self {
        case .unauthorized: "The server didn't accept the pairing token."
        case .server(503, let detail): detail.isEmpty ? "The server isn't ready (503)." : detail
        case .server(let status, let detail): detail.isEmpty ? "Server error \(status)." : detail
        case .transport(let message): message
        case .badResponse: "The server sent something unexpected."
        }
    }
}

/// Everything the app asks of the server. `LiveAPI` talks to app.py; `DemoAPI` serves sample data
/// for previews and the simulator demo.
protocol PendantAPI: Sendable {
    func health() async throws
    func status() async throws -> AppStatus
    func inbox() async throws -> InboxResponse
    func markRead(_ id: String) async throws
    /// Find my pendant: it chimes at its next check-in (within about a minute), even in quiet mode.
    func findPendant() async throws
    func alarms() async throws -> [Alarm]
    func addTimer(seconds: Int, label: String) async throws -> [Alarm]
    func addReminder(when: String, label: String) async throws -> [Alarm]
    func deleteAlarm(_ id: String) async throws -> [Alarm]
    func chat(_ text: String) async throws -> String
    func handoff(task: String, title: String) async throws -> String
    func memory() async throws -> [String]
    func saveMemory(_ facts: [String]) async throws -> [String]
    func notes() async throws -> [Note]
    func history(limit: Int) async throws -> [Exchange]
    func settings() async throws -> [String: SettingValue]
    func updateSettings(_ changes: [String: String]) async throws -> [String: SettingValue]
    func registerPush(token: String, sandbox: Bool, name: String) async throws -> Bool
    /// Spoken question -> the pendant's streamed answer: words and voice. `audio` is 16 kHz mono
    /// 16-bit PCM, sent while it's still being recorded (instant transcription hears it live);
    /// the answer starts once `audio` finishes.
    func talk(audio: AsyncStream<Data>) async throws -> AsyncThrowingStream<TalkFrame, any Error>
}

struct LiveAPI: PendantAPI {
    let pairing: Pairing

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 90   // /v1/chat can take a while
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    // MARK: plumbing

    private func request(_ method: String, _ path: String, query: [URLQueryItem] = [],
                         body: (any Encodable & Sendable)? = nil, auth: Bool = true) async throws -> Data {
        guard var comps = URLComponents(url: pairing.url.appending(path: path), resolvingAgainstBaseURL: false) else {
            throw APIError.badResponse
        }
        if !query.isEmpty { comps.queryItems = query }
        guard let url = comps.url else { throw APIError.badResponse }
        var req = URLRequest(url: url)
        req.httpMethod = method
        if auth { req.setValue("Bearer \(pairing.token)", forHTTPHeaderField: "Authorization") }
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONEncoder().encode(body)
        }
        let data: Data, response: URLResponse
        do {
            (data, response) = try await Self.session.data(for: req)
        } catch let e as URLError where e.code == .cancelled {
            throw CancellationError()
        } catch {
            throw APIError.transport((error as? URLError)?.localizedDescription ?? "Can't reach the server.")
        }
        guard let http = response as? HTTPURLResponse else { throw APIError.badResponse }
        switch http.statusCode {
        case 200..<300:
            #if !WIDGET_EXTENSION
            // Something changed (a timer, find my pendant...): tell the pendant to check now.
            if method != "GET" { PendantLink.shared.nudge() }
            #endif
            return data
        case 401: throw APIError.unauthorized
        default:
            let detail = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.detail ?? ""
            throw APIError.server(status: http.statusCode, detail: detail)
        }
    }

    private func call<T: Decodable>(_ method: String, _ path: String, query: [URLQueryItem] = [],
                                    body: (any Encodable & Sendable)? = nil, auth: Bool = true) async throws -> T {
        let data = try await request(method, path, query: query, body: body, auth: auth)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw APIError.badResponse
        }
    }

    private struct ErrorBody: Decodable { var detail: String }
    private struct OK: Decodable {}

    // MARK: endpoints

    func health() async throws { let _: OK = try await call("GET", "health", auth: false) }
    func status() async throws -> AppStatus { try await call("GET", "v1/app/status") }
    func inbox() async throws -> InboxResponse { try await call("GET", "v1/inbox") }
    func markRead(_ id: String) async throws { let _: OK = try await call("POST", "v1/inbox/\(id)/read") }
    func findPendant() async throws { let _: OK = try await call("POST", "v1/find") }

    func alarms() async throws -> [Alarm] {
        let r: AlarmsResponse = try await call("GET", "v1/alarms"); return r.items
    }
    func addTimer(seconds: Int, label: String) async throws -> [Alarm] {
        struct Body: Encodable { let kind = "timer"; let seconds: Int; let label: String }
        let r: AlarmsResponse = try await call("POST", "v1/alarms", body: Body(seconds: seconds, label: label))
        return r.items
    }
    func addReminder(when: String, label: String) async throws -> [Alarm] {
        struct Body: Encodable { let kind = "reminder"; let when: String; let label: String }
        let r: AlarmsResponse = try await call("POST", "v1/alarms", body: Body(when: when, label: label))
        return r.items
    }
    func deleteAlarm(_ id: String) async throws -> [Alarm] {
        let r: AlarmsResponse = try await call("DELETE", "v1/alarms/\(id)"); return r.items
    }

    func chat(_ text: String) async throws -> String {
        let r: AnswerResponse = try await call("POST", "v1/chat", body: ["text": text]); return r.answer
    }
    func handoff(task: String, title: String) async throws -> String {
        let r: MessageResponse = try await call("POST", "v1/handoff", body: ["task": task, "title": title])
        return r.message
    }

    func memory() async throws -> [String] {
        let r: FactsBody = try await call("GET", "v1/memory"); return r.facts
    }
    func saveMemory(_ facts: [String]) async throws -> [String] {
        let r: FactsBody = try await call("PUT", "v1/memory", body: FactsBody(facts: facts)); return r.facts
    }
    func notes() async throws -> [Note] {
        let r: NotesResponse = try await call("GET", "v1/notes"); return r.items
    }
    func history(limit: Int) async throws -> [Exchange] {
        let r: HistoryResponse = try await call("GET", "v1/history", query: [URLQueryItem(name: "limit", value: String(limit))])
        return r.items
    }

    func settings() async throws -> [String: SettingValue] { try await call("GET", "v1/settings") }
    func updateSettings(_ changes: [String: String]) async throws -> [String: SettingValue] {
        try await call("PUT", "v1/settings", body: changes)
    }

    func registerPush(token: String, sandbox: Bool, name: String) async throws -> Bool {
        struct Body: Encodable { let token: String; let sandbox: Bool; let name: String }
        let r: RegisterResponse = try await call("POST", "v1/app/register", body: Body(token: token, sandbox: sandbox, name: name))
        return r.pushReady ?? false
    }

    func talk(audio: AsyncStream<Data>) async throws -> AsyncThrowingStream<TalkFrame, any Error> {
        guard var comps = URLComponents(url: pairing.url.appending(path: "v1/talk"), resolvingAgainstBaseURL: false) else {
            throw APIError.badResponse
        }
        comps.queryItems = [URLQueryItem(name: "raw", value: "1")]   // plain 16 kHz PCM, like the pendant
        guard let url = comps.url else { throw APIError.badResponse }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(pairing.token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        // Chunked upload: what's recorded goes out right away, through a bound stream pair.
        var input: InputStream?
        var output: OutputStream?
        Stream.getBoundStreams(withBufferSize: 64 * 1024, inputStream: &input, outputStream: &output)
        guard let input, let output else { throw APIError.badResponse }
        req.httpBodyStream = input
        let pump = UploadPump(output)
        Task.detached {
            pump.open()
            for await chunk in audio { pump.write(chunk) }
            pump.close()
        }
        let bytes: URLSession.AsyncBytes, response: URLResponse
        do {
            (bytes, response) = try await Self.session.bytes(for: req)
        } catch let e as URLError where e.code == .cancelled {
            throw CancellationError()
        } catch {
            throw APIError.transport((error as? URLError)?.localizedDescription ?? "Can't reach the server.")
        }
        guard let http = response as? HTTPURLResponse else { throw APIError.badResponse }
        switch http.statusCode {
        case 200..<300: break
        case 401: throw APIError.unauthorized
        default: throw APIError.server(status: http.statusCode, detail: "")
        }
        return AsyncThrowingStream { continuation in
            let reader = Task {
                var parser = TalkFrameParser()
                do {
                    // AsyncBytes is buffered underneath; handing each byte on keeps short
                    // frames (the transcript, each sentence) from waiting on later audio.
                    for try await byte in bytes {
                        for f in parser.feed(CollectionOfOne(byte)) { continuation.yield(f) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: (error as? URLError)?.code == .cancelled ? CancellationError() : error)
                }
            }
            // Stopping early hangs up, and the server stops Claude and the voice.
            continuation.onTermination = { _ in reader.cancel() }
        }
    }
}

/// Writes recorded audio into the request's body stream, off the main thread.
private final class UploadPump: @unchecked Sendable {
    // Only touched from the one detached task that owns the upload.
    private let stream: OutputStream
    private var failed = false

    init(_ stream: OutputStream) { self.stream = stream }

    func open() { stream.open() }

    func write(_ data: Data) {
        guard !failed else { return }
        data.withUnsafeBytes { raw in
            guard var p = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            var left = raw.count
            while left > 0 {
                let n = stream.write(p, maxLength: left)
                if n <= 0 { failed = true; return }   // the request ended (cancelled or failed)
                p += n
                left -= n
            }
        }
    }

    func close() { stream.close() }
}
