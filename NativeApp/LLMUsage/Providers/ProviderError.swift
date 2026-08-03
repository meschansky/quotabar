import Foundation

/// Why a provider could not report usage.
///
/// Messages are shown to the user and included in diagnostics, so they must
/// never carry a token, header or file content — only what went wrong.
enum ProviderError: Error, Equatable {
    /// The CLI is not installed, or has never been run.
    case notInstalled(String)
    /// Credentials are missing or expired; only the user can fix it.
    case needsLogin(String)
    /// The data was there but not in a shape this build understands.
    case invalidPayload(String)
    /// Reachable but unusable right now — network, permissions, empty logs.
    case unavailable(String)
    case timedOut

    /// A short sentence for the provider row.
    var displayMessage: String {
        switch self {
        case .notInstalled(let detail): detail
        case .needsLogin(let detail): detail
        case .invalidPayload(let detail): detail
        case .unavailable(let detail): detail
        case .timedOut: "timed out"
        }
    }
}
