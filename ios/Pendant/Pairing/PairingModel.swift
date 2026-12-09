import Foundation

/// Checks a scanned or typed pairing against the server before saving it.
@MainActor
@Observable
final class PairingModel {
    var urlText = ""
    var token = ""
    private(set) var isChecking = false
    var error: String?

    /// The QR code holds `{"url": "https://…", "token": "…"}`.
    func accept(scanned payload: String) -> Pairing? {
        struct Payload: Decodable { let url: String; let token: String }
        guard let data = payload.data(using: .utf8),
              let p = try? JSONDecoder().decode(Payload.self, from: data),
              let url = Self.normalize(p.url) else {
            error = "That isn't a Pendant pairing code."
            return nil
        }
        return Pairing(url: url, token: p.token.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func manualPairing() -> Pairing? {
        guard let url = Self.normalize(urlText) else {
            error = "Enter the server address, like https://1-2-3-4.sslip.io"
            return nil
        }
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { error = "Enter the token."; return nil }
        return Pairing(url: url, token: t)
    }

    /// GET /health, then GET /v1/app/status with the token. Returns true when both work.
    func verify(_ pairing: Pairing) async -> Bool {
        isChecking = true
        error = nil
        defer { isChecking = false }
        let api = LiveAPI(pairing: pairing)
        do {
            try await api.health()
        } catch {
            self.error = "Can't reach \(pairing.url.host() ?? "the server"). Check the address and that the server is running."
            return false
        }
        do {
            _ = try await api.status()
            return true
        } catch APIError.unauthorized {
            self.error = "The server didn't accept that token. Make a new code with sudo pendant-connect > 6."
        } catch {
            self.error = error.localizedDescription
        }
        return false
    }

    static func normalize(_ text: String) -> URL? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        guard !s.isEmpty else { return nil }
        if !s.contains("://") { s = "https://" + s }
        guard let url = URL(string: s), let scheme = url.scheme, ["https", "http"].contains(scheme), url.host() != nil else {
            return nil
        }
        return url
    }
}
