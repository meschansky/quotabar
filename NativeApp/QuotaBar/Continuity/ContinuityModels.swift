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
    static let relayReceiptLimit = 10
    static let relayExpiry: TimeInterval = 7 * 24 * 3_600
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
    /// Hashed project path, so relay matching can compare projects without
    /// anything carrying the path itself.
    var projectFingerprint: String = ""
}

struct WorkspaceEvidence: Equatable, Sendable {
    let branch: String?
    let statusLines: [String]
    let diffStat: String?
    let lastCommitSubject: String?
    let unavailableReason: String?
    var headSHA: String?

    init(branch: String?,
         statusLines: [String],
         diffStat: String?,
         lastCommitSubject: String?,
         unavailableReason: String?,
         headSHA: String? = nil) {
        self.branch = branch
        self.statusLines = statusLines
        self.diffStat = diffStat
        self.lastCommitSubject = lastCommitSubject
        self.unavailableReason = unavailableReason
        self.headSHA = headSHA
    }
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

/// Non-sensitive notification debounce state. It contains no transcript,
/// project, provider, Git, or handoff content.
struct ContinuityAlertMemory: Codable, Equatable, Sendable {
    var lastSuggestionID: String?
    var lastDeliveredAt: Date?
    /// Pickup and return alerts dedupe separately: one relay may legitimately
    /// produce one of each.
    var lastPickupRelayID: String?
    var lastReturnRelayID: String?
}

// MARK: - Relay

/// What the repository looked like when a handoff was copied. Only a branch
/// name, a commit SHA, and a hashed digest of the short status — never file
/// names, diff contents, or the repository path.
struct ContinuityGitBaseline: Codable, Equatable, Sendable {
    let branch: String?
    let headSHA: String?
    let statusDigest: String
    let changedFileCount: Int

    init(evidence: WorkspaceEvidence) {
        branch = evidence.branch
        headSHA = evidence.headSHA
        statusDigest = ContinuityFingerprint.make(evidence.statusLines)
        changedFileCount = evidence.statusLines.count
    }

    init(branch: String?, headSHA: String?, statusDigest: String,
         changedFileCount: Int) {
        self.branch = branch
        self.headSHA = headSHA
        self.statusDigest = statusDigest
        self.changedFileCount = changedFileCount
    }
}

enum ContinuityRelayStatus: String, Codable, Equatable, Sendable {
    case awaitingPickup
    case needsConfirmation
    case active
    case returnAvailable
    case completed
}

/// One tracked handoff, from the moment its pack was copied.
///
/// Everything here is metadata: provider IDs, opaque session fingerprints, a
/// hashed project fingerprint, timestamps, and Git baseline facts. No prompt,
/// response, handoff Markdown, file name, or repository path is ever stored.
struct ContinuityRelayReceipt: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let sourceProvider: ProviderID
    let targetProvider: ProviderID
    let sourceSessionID: String
    var targetSessionID: String?
    /// Only populated while the match is ambiguous, so the UI can ask.
    var candidateSessionIDs: [String] = []
    /// Sessions the user said were not this handoff. Kept so the same
    /// ambiguity is not asked again on every refresh.
    var rejectedSessionIDs: [String] = []

    let projectFingerprint: String
    let createdAt: Date
    var pickedUpAt: Date?
    var lastActivityAt: Date?

    let gitBaseline: ContinuityGitBaseline?
    var status: ContinuityRelayStatus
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

/// The one place relay receipts are read from and written to. Backed by
/// `SettingsStore`, which refuses both while Continuity Mode is off.
protocol ContinuityRelayStoring: AnyObject, Sendable {
    var continuityRelayReceipts: [ContinuityRelayReceipt] { get set }
}

enum ContinuityFingerprint {
    static func make(_ parts: [String]) -> String {
        let data = Data(parts.joined(separator: "\u{1F}").utf8)
        return SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }.joined()
    }

    /// Stable hash of a project directory. The raw path never leaves memory,
    /// so a stored receipt cannot say which repository it belongs to.
    static func project(_ url: URL) -> String {
        let canonical = url.resolvingSymlinksInPath().standardizedFileURL.path
        let trimmed = canonical.count > 1 && canonical.hasSuffix("/")
            ? String(canonical.dropLast())
            : canonical
        return make(["project", trimmed])
    }
}
