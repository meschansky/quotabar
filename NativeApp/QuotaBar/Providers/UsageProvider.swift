import Foundation

/// Whether a provider can report at all, before asking it for numbers.
enum ConnectionState: Equatable, Sendable {
    case connected
    case notInstalled
    /// The user must log in themselves — we never run a login command for them.
    case needsLogin(String)
    case unavailable(String)
}

/// One CLI's usage, however it happens to be obtained.
protocol UsageProvider: Sendable {
    var id: ProviderID { get }
    func detect() async -> ConnectionState
    func fetchUsage(now: Date) async throws -> UsageSnapshot
}

/// Timestamp parsing shared by the providers.
enum ISO8601 {

    /// Parses the timestamps these CLIs write, preserving sub-millisecond
    /// precision.
    ///
    /// `ISO8601DateFormatter` truncates fractional seconds to milliseconds, but
    /// Grok writes microseconds and the reference implementation keeps all six
    /// digits — so the fraction is split off and added back by hand.
    static func date(from text: String) -> Date? {
        var body = text
        if body.hasSuffix("Z") {
            body = String(body.dropLast()) + "+00:00"
        }

        var fraction: Double = 0
        if let dot = body.firstIndex(of: ".") {
            let afterDot = body.index(after: dot)
            let digits = body[afterDot...].prefix { $0.isNumber }
            if !digits.isEmpty {
                fraction = Double("0.\(digits)") ?? 0
                body.removeSubrange(dot..<body.index(afterDot, offsetBy: digits.count))
            }
        }

        // Built per call rather than shared: `ISO8601DateFormatter` is not
        // Sendable, and a handful of parses per refresh is not worth a lock.
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        guard let whole = formatter.date(from: body) else { return nil }
        return whole.addingTimeInterval(fraction)
    }
}

/// What the user can safely do when a provider cannot report.
///
/// Every one of these is an instruction, never an action: the app does not run
/// login commands, launch CLIs, or touch anyone's credentials on their behalf.
enum RecoveryAction {
    static func instruction(for provider: ProviderID,
                            state: ConnectionState) -> String? {
        switch (provider, state) {
        case (_, .connected):
            nil
        case (.claude, .needsLogin), (.claude, .unavailable):
            "In Terminal, run: claude — then type /login. "
                + "QuotaBar never signs in for you."
        case (.claude, .notInstalled):
            "Install Claude Code, then in Terminal run: claude — and type "
                + "/login once."
        case (.codex, _):
            "In Terminal, run: codex — and sign in there. Its usage comes "
                + "from the session log it writes."
        case (.grok, _):
            "In Terminal, run: grok — and sign in there. Its usage comes "
                + "from the billing log it writes."
        case (.gemini, _):
            "In Terminal, run: gemini — and sign in there. Its figures stay "
                + "approximate either way."
        case (.opendesign, _), (.kimi, _), (.kiro, _),
             (.qwen, _), (.copilot, _):
            ProviderCatalog.entry(for: provider)?.setupInstructions
        }
    }
}
