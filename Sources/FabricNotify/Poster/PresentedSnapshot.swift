internal import FabricCore
internal import FabricStore
internal import os

/// The reconciler's store reads (PN 1.8.3 step 2): every row the OS should show (`pending` or `delivered`), ring
/// lane first, then by decision, read in one snapshot after the delivered list returned, and the payloads of the
/// rows the pass adds.
///
/// The live rows are read as headers, without payloads: a pass over a backlog of 30,000 pending rows used to read
/// and unseal every payload and hold them all at once (about 70 MB of the agent's footprint, BB-A22), although it
/// adds at most `ReconcilerPlan.addLimit` of them. `requests(for:in:)` opens only the planned adds' payloads, in a
/// second snapshot, and only at the revision the plan saw: a row decided again in between is left for the next
/// pass, which follows at once. A payload that does not open or decode is `unreadable`, so the pass rejects that one
/// row instead of failing (one bad row never blocks the lane).
enum PresentedSnapshot {
    /// The live rows' headers, ring lane first, then by decision, comparing each row's adding build with `build`.
    static func live(build: BuildStamp, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [PresentedHeader] {
        var rows = try snapshot.query(PresentedHeaderQuery.all, build.bytes)
        rows.sort { first, second in
            switch (first.lane, second.lane) {
            case (.ringing, .messages): true
            case (.messages, .ringing): false
            case (.ringing, .ringing), (.messages, .messages): first.decisionSeq < second.decisionSeq
            }
        }
        return rows
    }

    /// The identifiers of pending first presents (never added), which the inherited set and the sightings track.
    static func pendingFirstPresents(_ rows: [PresentedHeader]) -> Set<NotificationIdentifier> {
        var identifiers: Set<NotificationIdentifier> = []
        for row in rows where row.state == .pending && row.added == nil {
            identifiers.insert(row.identifier)
        }
        return identifiers
    }

    /// Opens the payload of each of `revisions` that is still live at that revision; a row decided again, or no
    /// longer live, is absent from the result.
    static func requests(
        for revisions: [PresentedRevision], in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> [PresentedRevision: LiveRequest] {
        var requests: [PresentedRevision: LiveRequest] = [:]
        for revision in revisions {
            guard let row = try snapshot.query(PresentedQuery.byIdentifier, revision.identifier.rawValue).first,
                row.revision == revision.revision, row.state == .pending || row.state == .delivered
            else {
                continue
            }
            requests[revision] = try request(of: row, in: snapshot)
        }
        return requests
    }

    /// One row's request; only a corrupt payload is `unreadable`, every other failure (a locked sealing key, I/O)
    /// propagates.
    private static func request(of row: PresentedRow, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> LiveRequest {
        do {
            guard let request = try PresentedPayload.request(of: row, in: snapshot) else {
                return .unreadable
            }
            return .request(request)
        } catch {
            guard case .corruptRow = error else {
                throw error
            }
            Log.notifications.fault("a presented row's payload does not decode; the row is rejected")
            return .unreadable
        }
    }
}
