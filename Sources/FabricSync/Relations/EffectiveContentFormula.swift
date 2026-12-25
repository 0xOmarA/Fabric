internal import FabricCore
internal import FabricE2EE
internal import FabricStore

/// The effective content formula (DC 8.3, D20, relations modes 1 and 4).
extension RelationFormulas {
    /// The effective content pointer of the stored event `event`.
    ///
    /// The winning edit is the valid replacement with the greatest `origin_server_ts`, ties broken by the
    /// lexicographically greatest event ID (spec "Client behaviour" of event replacements). A redacted
    /// original makes its edits irrelevant: it renders as redacted, with no edit and no queued edit. A
    /// redacted edit has no relation row, so the next valid edit wins and the original reverts when none is
    /// left. The latest queued own edit (by queue order) is kept beside the confirmed one because it is the
    /// user's newest intent (DC 8.1).
    ///
    /// `content_version` hashes the event's stored bytes (the redacted form once redacted), the winning
    /// edit's stored bytes and the decryption versions of both, so every consumer detects staleness by
    /// comparing versions.
    mutating func effective<Store: RelationsReading & ~Copyable>(
        of event: RelationEvent, replacements: [ReplacementInput], outgoing: [OutgoingContribution],
        in store: borrowing Store
    ) throws(StoreFailure) -> EffectiveContentValue {
        let live = event.redaction == .none
        let winner = live ? replacements.max { ($0.orderTimestamp, $0.id) < ($1.orderTimestamp, $1.id) } : nil
        let pending = outgoing.compactMap { contribution -> OutgoingEdit? in
            guard case .edit(let edit) = contribution, edit.target == event.nid else {
                return nil
            }
            return edit
        }.max { ($0.createdCommit, $0.laneSequence) < ($1.createdCommit, $1.laneSequence) }
        var digester = ContentDigester()
        try absorb(event, into: &digester, in: store)
        if let winner, let edit = try self.event(winner.relating, in: store) {
            digester.add(1)
            try absorb(edit, into: &digester, in: store)
        } else {
            digester.add(0)
        }
        return EffectiveContentValue(
            event: event.nid, edit: winner?.relating, pendingEdit: live ? pending?.transaction : nil,
            editCount: live ? Int64(replacements.count) : 0, contentVersion: digester.finish())
    }

    /// Adds an event's stored bytes and decryption version to a content version.
    private mutating func absorb<Store: RelationsReading & ~Copyable>(
        _ event: RelationEvent, into digester: inout ContentDigester, in store: borrowing Store
    ) throws(StoreFailure) {
        digester.add(event.raw)
        guard event.isEncrypted else {
            digester.add(0)
            return
        }
        if let payload = try plaintext(of: event, in: store) {
            digester.add(1)
            // Stored content versions use the eight big-endian bytes, with the digest's byte-string tag.
            digester.add((0..<8).reversed().map { UInt8(truncatingIfNeeded: payload.version >> (8 * $0)) })
        } else {
            digester.add(2)
        }
    }
}
