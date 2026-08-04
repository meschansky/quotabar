import CryptoKit
import Foundation

enum ContinuityLimits {
    static let manualSessionHorizon: TimeInterval = 24 * 3_600
    static let proactiveSessionRecency: TimeInterval = 15 * 60
    static let candidateFilesPerSource = 20
    static let transcriptTailBytes = 512 * 1_024
    static let excerptCharacters = 4_000
    static let maximumPackCharacters = 12_000
    static let gitOutputBytes = 32 * 1_024
    static let commandTimeout: TimeInterval = 3
}

struct HandoffSession: Equatable, Identifiable, Sendable {
    let id: String
    let provider: ProviderID
    let transcriptURL: URL
    let projectURL: URL
    let modifiedAt: Date
    let latestUserText: String?
    let latestAssistantText: String?
}

/// Safe to publish to SwiftUI. The coordinator keeps the corresponding full
/// HandoffSession in a private dictionary keyed by this opaque fingerprint.
struct HandoffSessionSummary: Equatable, Identifiable, Sendable {
    let id: String
    let provider: ProviderID
    let projectName: String
    let modifiedAt: Date
    let hasUserText: Bool
    let hasAssistantText: Bool
}

struct WorkspaceEvidence: Equatable, Sendable {
    let branch: String?
    let statusLines: [String]
    let diffStat: String?
    let lastCommitSubject: String?
    let unavailableReason: String?
}

enum ContinuityReason: Equatable, Sendable {
    case forecastRunningOut(emptyIn: TimeInterval?, leadTime: TimeInterval?)
    case cannotFitTypicalFeature
}

struct ContinuitySuggestion: Equatable, Sendable {
    let sessionID: String
    let source: ProviderID
    let target: ProviderID
    let targetCapacityHours: Double
    let targetRateEstimated: Bool
    let reason: ContinuityReason
    var id: String { ContinuityFingerprint.make([sessionID, target.rawValue]) }
}

/// The only Continuity state allowed to survive a relaunch. It contains no
/// transcript, project, provider, Git, or handoff content.
struct ContinuityAlertMemory: Codable, Equatable, Sendable {
    var lastSuggestionID: String?
    var lastDeliveredAt: Date?
}

enum ContinuityState: Equatable, Sendable {
    case disabled
    case scanning
    case noRecentSession
    case ready(sessions: [HandoffSessionSummary], suggestion: ContinuitySuggestion?)
    case failed(message: String)
}

protocol HandoffSessionSource: Sendable {
    var provider: ProviderID { get }
    func recentSessions(home: URL, since: Date) async -> [HandoffSession]
}

enum ContinuityFingerprint {
    static func make(_ parts: [String]) -> String {
        let data = Data(parts.joined(separator: "\u{1F}").utf8)
        return SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }.joined()
    }
}
