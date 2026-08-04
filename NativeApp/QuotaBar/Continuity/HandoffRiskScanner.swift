import Foundation

/// Conservative warning detection for handoff draft text.
///
/// Warnings are not a redaction guarantee. Pattern checks cannot prove
/// content is safe — the user must still review before copy.
enum HandoffRisk: String, Equatable, Sendable, CaseIterable {
    case possibleAPIKey
    case possibleBearerToken
    case possiblePrivateKey
    case possibleEnvironmentSecret
    case credentialPath
}

struct HandoffRiskScanner: Sendable {
    /// Shown whenever any risk is present. Never claim content is safe.
    static let reviewWarning =
        "Review carefully; pattern checks cannot prove content is safe."

    init() {}

    func scan(_ session: HandoffSession) -> [HandoffRisk] {
        var parts: [String] = []
        if let user = session.latestUserText { parts.append(user) }
        if let assistant = session.latestAssistantText { parts.append(assistant) }
        return scan(parts.joined(separator: "\n"))
    }

    func scan(_ text: String) -> [HandoffRisk] {
        guard !text.isEmpty else { return [] }
        var found: [HandoffRisk] = []

        if text.range(of: #"\bsk-[A-Za-z0-9_\-]{16,}"#,
                      options: .regularExpression) != nil {
            found.append(.possibleAPIKey)
        }
        if text.range(of: #"\bBearer\s+[A-Za-z0-9\-._~+/]+=*"#,
                      options: .regularExpression) != nil {
            found.append(.possibleBearerToken)
        }
        if text.range(of: #"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----"#,
                      options: .regularExpression) != nil {
            found.append(.possiblePrivateKey)
        }
        if text.range(
            of: #"(?i)\b[A-Z][A-Z0-9_]*(?:API[_-]?KEY|SECRET|TOKEN|PASSWORD|PASSWD)\s*="#,
            options: .regularExpression) != nil {
            found.append(.possibleEnvironmentSecret)
        }
        if text.range(of: #"(?i)\.credentials\.json\b"#,
                      options: .regularExpression) != nil {
            found.append(.credentialPath)
        }
        return found
    }
}
