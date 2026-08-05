import Foundation

enum ActivityCategory: String, Codable, CaseIterable, Hashable, Sendable {
    case buildEdit = "build_edit"
    case debugTest = "debug_test"
    case planDesign = "plan_design"
    case reviewExplain = "review_explain"
    case researchExplore = "research_explore"
    case unclassified

    static let displayOrder: [Self] = [
        .buildEdit, .debugTest, .planDesign, .reviewExplain,
        .researchExplore, .unclassified,
    ]
}

enum ActivityConfidence: String, Codable, Hashable, Sendable {
    case high, medium, unclassified

    static func lowest(_ values: some Sequence<Self>) -> Self {
        values.min { rank($0) < rank($1) } ?? .unclassified
    }

    private static func rank(_ value: Self) -> Int {
        switch value {
        case .unclassified: 0
        case .medium: 1
        case .high: 2
        }
    }
}

struct ActivityClassification: Equatable, Sendable {
    let category: ActivityCategory
    let confidence: ActivityConfidence
}

struct ActivitySegmentEvidence: Equatable, Sendable {
    let provider: ProviderID
    let startedAt: Date
    let endedAt: Date
    let category: ActivityCategory
    let confidence: ActivityConfidence
    let usageWeight: Double?
}

struct ActivityWindowKey: Codable, Equatable, Hashable, Sendable {
    let provider: ProviderID
    let label: String
    let resetsAt: Date?
}

struct ActivityAttributionSlice: Codable, Equatable, Sendable {
    let intervalStart: Date
    let intervalEnd: Date
    let window: ActivityWindowKey
    let category: ActivityCategory
    let quotaDelta: Double
    let confidence: ActivityConfidence
}

struct ActivityBreakdownRow: Equatable, Identifiable, Sendable {
    let category: ActivityCategory
    let percent: Double
    let shareOfUsage: Double
    let confidence: ActivityConfidence

    var id: ActivityCategory { category }
}

struct ActivityBreakdown: Equatable, Sendable {
    let window: ActivityWindowKey
    let totalPercent: Double
    let approximateTotal: Bool
    let rows: [ActivityBreakdownRow]
    let classifiedCoverage: Double?
    let liveSegmentCount: Int?
    let reconciledDown: Bool
}

enum ActivityAttributionLimits {
    static let candidateFilesPerSource = 40
    static let transcriptTailBytes = 2 * 1_024 * 1_024
    static let maximumUserTextCharacters = 4_000
    static let maximumToolNamesPerSegment = 200
    static let maximumSegmentsPerFile = 2_000
}
