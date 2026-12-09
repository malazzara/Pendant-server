import AppIntents
import Foundation

/// What Siri and Shortcuts say when an intent fails. Only errors of this kind show a real
/// message there; a plain `Error` comes out as "something went wrong".
struct PendantIntentError: Error, CustomLocalizedStringResourceConvertible {
    let message: String
    var localizedStringResource: LocalizedStringResource { "\(message)" }

    static let notPaired = PendantIntentError(message: "Open Pendant and pair it with your server first.")
}

enum IntentAPI {
    /// The server from the Keychain. Intents run without the app's UI, so they read it directly.
    static func live() throws -> LiveAPI {
        guard let pairing = Keychain.load() else { throw PendantIntentError.notPaired }
        return LiveAPI(pairing: pairing)
    }

    /// Runs a server call and turns its failure into a message Siri can say.
    static func run<T: Sendable>(_ body: (LiveAPI) async throws -> T) async throws -> T {
        let api = try live()
        do {
            return try await body(api)
        } catch let error as APIError {
            throw PendantIntentError(message: error.errorDescription ?? "The server didn't answer.")
        }
    }
}
