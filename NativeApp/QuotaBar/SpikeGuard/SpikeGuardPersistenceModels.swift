import Foundation

/// One spike event's aggregate-only persisted state: a window key plus the
/// numeric envelope `SpikeGuardEngine` computed for it. No project, path,
/// session, prompt, or transcript value belongs on this type, and the
/// `spike_events` table it mirrors has no column that could carry one.
struct PersistedSpikeEvent: Codable, Equatable, Sendable {
    let eventID: UUID
    let key: SpikeWindowKey
    let startedAt: Date
    let lastSeenAt: Date
    let endedAt: Date?
    let observedRate: Double
    let baselineMedianRate: Double
    let baselineP90Rate: Double
    let multiplier: Double
    let consumedPercent: Double
    let phase: SpikeGuardPhase
    let userAction: SpikeGuardUserAction
    let remindAt: Date?
}
