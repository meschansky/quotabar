import Foundation
import Security

/// Claude Code's usage, from the account's own usage endpoint.
///
/// The access token is read from the credentials Claude Code already stores. It
/// is sent to Anthropic and nowhere else, and is never logged, persisted or
/// included in an error message.
struct ClaudeProvider: UsageProvider {

    let id = ProviderID.claude

    var usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    var keychainService = "Claude Code-credentials"
    var credentialsFile = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".claude/.credentials.json")
    var session: URLSession = .shared
    /// Whether the Keychain may be consulted. Off for background refreshes; a
    /// user-initiated "Connect Claude" action turns it on for one read.
    var allowsKeychainPrompt = false

    /// Response key to window label, in display order.
    static let windowKeys: [(key: String, label: String)] = [
        ("five_hour", "5h"), ("seven_day", "week"), ("seven_day_opus", "opus"),
    ]

    static let loginPrompt = "re-login: open Claude Code"

    // MARK: - Parsing

    /// Windows from a usage response. Unknown keys are ignored so a new window
    /// appearing server-side cannot break the ones we do understand.
    static func parseUsage(data: Data) throws -> [UsageWindow] {
        guard let root = try? JSONSerialization.jsonObject(with: data),
              let object = root as? [String: Any] else {
            throw ProviderError.invalidPayload("usage response was not an object")
        }

        let windows = windowKeys.compactMap { key, label -> UsageWindow? in
            guard let window = object[key] as? [String: Any],
                  let utilization = window["utilization"] as? NSNumber else { return nil }
            let resetsAt = (window["resets_at"] as? String).flatMap(ISO8601.date(from:))
            return UsageWindow(label: label, usedPercent: utilization.doubleValue,
                               resetsAt: resetsAt, approximate: false)
        }

        guard !windows.isEmpty else {
            throw ProviderError.invalidPayload("usage response format changed")
        }
        return windows
    }

    struct Credentials: Equatable {
        let accessToken: String
        let expiresAt: Date?
    }

    /// `expiresAt` is milliseconds since the epoch in Claude Code's file.
    static func parseCredentials(_ data: Data) -> Credentials? {
        guard let root = try? JSONSerialization.jsonObject(with: data),
              let object = root as? [String: Any],
              let oauth = object["claudeAiOauth"] as? [String: Any],
              let token = oauth["accessToken"] as? String, !token.isEmpty
        else { return nil }
        let expiry = (oauth["expiresAt"] as? NSNumber)
            .map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
        return Credentials(accessToken: token, expiresAt: expiry)
    }

    // MARK: - Credentials

    /// Reads Claude Code's own credentials — the file first, the Keychain only
    /// if the user has asked for it.
    ///
    /// Deliberately read-only, and deliberately without an OAuth refresh:
    /// Anthropic rotates refresh tokens, so spending Claude Code's would log the
    /// user out of their own CLI. An expired token becomes "please log in", and
    /// the stale cache covers the gap.
    func credentials() -> Credentials? {
        if let data = try? Data(contentsOf: credentialsFile),
           let parsed = Self.parseCredentials(data) {
            return parsed
        }
        guard allowsKeychainPrompt, let data = keychainData() else { return nil }
        return Self.parseCredentials(data)
    }

    /// Reads the Keychain item. **Only ever call this from a user-initiated
    /// action**, never from a background refresh.
    ///
    /// The item belongs to Claude Code, so reading it from another binary makes
    /// securityd raise an approval dialog, and `SecItemCopyMatching` blocks
    /// until the user answers — indefinitely if nobody is at the keyboard.
    /// `kSecUseAuthenticationUIFail` does not prevent this: it governs the
    /// data-protection keychain, not a legacy ACL prompt. Measured: a refresh
    /// that reached this call sat blocked for ten minutes.
    private func keychainData() -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else {
            return nil
        }
        return item as? Data
    }

    // MARK: - UsageProvider

    func detect() async -> ConnectionState {
        guard let credentials = credentials() else {
            return FileManager.default.fileExists(atPath: credentialsFile.path)
                ? .needsLogin(Self.loginPrompt)
                : .notInstalled
        }
        guard let expiry = credentials.expiresAt, expiry > Date() else {
            return .needsLogin(Self.loginPrompt)
        }
        return .connected
    }

    func fetchUsage(now: Date) async throws -> UsageSnapshot {
        guard let credentials = credentials() else {
            throw ProviderError.needsLogin(Self.loginPrompt)
        }
        // A token about to expire is treated as expired: better a clear prompt
        // than a request that fails halfway through a refresh.
        guard let expiry = credentials.expiresAt,
              expiry.timeIntervalSince(now) > 60 else {
            throw ProviderError.needsLogin(Self.loginPrompt)
        }

        var request = URLRequest(url: usageURL)
        request.setValue("Bearer \(credentials.accessToken)",
                         forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.timeoutInterval = UsageCoordinator.defaultProviderTimeout

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse,
           !(200..<300).contains(http.statusCode) {
            if http.statusCode == 401 || http.statusCode == 403 {
                throw ProviderError.needsLogin(Self.loginPrompt)
            }
            throw ProviderError.unavailable("usage endpoint returned \(http.statusCode)")
        }

        return UsageSnapshot(provider: id, windows: try Self.parseUsage(data: data),
                             status: .ok, fetchedAt: now)
    }
}
