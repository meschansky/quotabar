import Foundation

/// Pure matching for tracked handoffs.
///
/// A relay is claimed by evidence only: the right provider, the same project
/// fingerprint, activity after the handoff was copied, and actual message
/// content. Nothing is added to the copied prompt, so a match is an inference
/// about local session files — never a claim that the work is going well or is
/// finished. When more than one session fits, the engine asks instead of
/// guessing.
struct ContinuityRelayEngine: Sendable {

    init() {}

    // MARK: - Reconcile

    /// Advance every receipt against the sessions seen by this refresh.
    ///
    /// `providersWithCapacity` are the providers that currently have room to
    /// take work back; a relay whose original provider is in that set offers a
    /// return handoff.
    func reconcile(
        receipts: [ContinuityRelayReceipt],
        sessions: [HandoffSessionSummary],
        providersWithCapacity: Set<ProviderID>,
        now: Date
    ) -> [ContinuityRelayReceipt] {
        var claimed = Set(receipts.compactMap(\.targetSessionID))
        var result: [ContinuityRelayReceipt] = []

        for var receipt in Self.prune(receipts, now: now) {
            switch receipt.status {
            case .completed:
                result.append(receipt)
                continue

            case .awaitingPickup, .needsConfirmation:
                let candidates = self.candidates(
                    for: receipt, sessions: sessions, claimed: claimed)
                switch candidates.count {
                case 0:
                    receipt.candidateSessionIDs = []
                    receipt.status = .awaitingPickup
                case 1:
                    let match = candidates[0]
                    receipt.targetSessionID = match.id
                    receipt.candidateSessionIDs = []
                    receipt.pickedUpAt = receipt.pickedUpAt ?? now
                    receipt.lastActivityAt = match.modifiedAt
                    receipt.status = .active
                    claimed.insert(match.id)
                default:
                    receipt.candidateSessionIDs = candidates.map(\.id)
                    receipt.status = .needsConfirmation
                }

            case .active, .returnAvailable:
                if let targetID = receipt.targetSessionID,
                   let session = sessions.first(where: { $0.id == targetID }) {
                    receipt.lastActivityAt = max(
                        receipt.lastActivityAt ?? session.modifiedAt,
                        session.modifiedAt)
                }
                receipt.status = providersWithCapacity.contains(receipt.sourceProvider)
                    ? .returnAvailable
                    : .active
            }

            result.append(receipt)
        }
        return result
    }

    /// A session belongs to a relay only if every condition holds.
    private func candidates(
        for receipt: ContinuityRelayReceipt,
        sessions: [HandoffSessionSummary],
        claimed: Set<String>
    ) -> [HandoffSessionSummary] {
        sessions.filter { session in
            session.provider == receipt.targetProvider
                && session.projectFingerprint == receipt.projectFingerprint
                && !session.projectFingerprint.isEmpty
                && session.modifiedAt > receipt.createdAt
                && (session.hasUserText || session.hasAssistantText)
                && session.id != receipt.sourceSessionID
                && !receipt.rejectedSessionIDs.contains(session.id)
                && !claimed.contains(session.id)
        }
        .sorted { $0.modifiedAt > $1.modifiedAt }
    }

    // MARK: - User decisions

    /// Resolve an ambiguous match to the session the user named.
    func confirm(
        relayID: String,
        sessionID: String,
        in receipts: [ContinuityRelayReceipt],
        sessions: [HandoffSessionSummary],
        now: Date
    ) -> [ContinuityRelayReceipt] {
        map(relayID, in: receipts) { receipt in
            guard receipt.candidateSessionIDs.contains(sessionID) else { return }
            receipt.targetSessionID = sessionID
            receipt.candidateSessionIDs = []
            receipt.pickedUpAt = receipt.pickedUpAt ?? now
            receipt.lastActivityAt =
                sessions.first { $0.id == sessionID }?.modifiedAt ?? now
            receipt.status = .active
        }
    }

    /// "Not this session" — remember the rejection so it is not offered again.
    func reject(
        relayID: String,
        sessionID: String,
        in receipts: [ContinuityRelayReceipt]
    ) -> [ContinuityRelayReceipt] {
        map(relayID, in: receipts) { receipt in
            if !receipt.rejectedSessionIDs.contains(sessionID) {
                receipt.rejectedSessionIDs.append(sessionID)
            }
            receipt.candidateSessionIDs.removeAll { $0 == sessionID }
            if receipt.targetSessionID == sessionID {
                receipt.targetSessionID = nil
                receipt.pickedUpAt = nil
                receipt.lastActivityAt = nil
            }
            receipt.status = receipt.candidateSessionIDs.count > 1
                ? .needsConfirmation
                : .awaitingPickup
        }
    }

    func complete(relayID: String, in receipts: [ContinuityRelayReceipt])
        -> [ContinuityRelayReceipt] {
        map(relayID, in: receipts) { $0.status = .completed }
    }

    /// "Stop tracking" — the receipt is dropped outright, not archived.
    func stopTracking(relayID: String, in receipts: [ContinuityRelayReceipt])
        -> [ContinuityRelayReceipt] {
        receipts.filter { $0.id != relayID }
    }

    private func map(
        _ relayID: String,
        in receipts: [ContinuityRelayReceipt],
        _ transform: (inout ContinuityRelayReceipt) -> Void
    ) -> [ContinuityRelayReceipt] {
        receipts.map { receipt in
            guard receipt.id == relayID else { return receipt }
            var updated = receipt
            transform(&updated)
            return updated
        }
    }

    // MARK: - Pruning

    /// Drop unfinished receipts older than the expiry, then keep only the
    /// newest few. Completed receipts age out on the same clock.
    static func prune(
        _ receipts: [ContinuityRelayReceipt],
        now: Date,
        limit: Int = ContinuityLimits.relayReceiptLimit,
        expiry: TimeInterval = ContinuityLimits.relayExpiry
    ) -> [ContinuityRelayReceipt] {
        receipts
            .filter { now.timeIntervalSince($0.createdAt) < expiry }
            .sorted { $0.createdAt > $1.createdAt }
            .prefix(limit)
            .map { $0 }
    }
}
