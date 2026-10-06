internal import FabricCore
internal import FabricStore
internal import os

/// The reconciler's store read (PN 1.8.3 step 2): every row the OS should show (`pending` or `delivered`), ring
/// lane first, then by decision, read in one snapshot after the delivered list returned.
///
/// Pending rows' sealed requests are opened; a payload that does not open or decode is `unreadable`, so the pass
/// rejects that one row instead of failing (one bad row never blocks the lane). Delivered rows are opened only
/// under `codeIdentityBoundList`, the one mode that may re-add them, so a pass over 500 delivered notifications
/// does not unseal 500 payloads (PN 1.15).
enum PresentedSnapshot {
    /// The live rows.
    static func live(list: DeliveredListMode, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [LiveRow] {
        var rows: [LiveRow] = []
        for row in try snapshot.query(PresentedLiveQuery.all, NoBindings()) {
            switch (row.state, list) {
            case (.pending, _), (.delivered, .codeIdentityBoundList):
                rows.append(LiveRow(row: row, request: try request(of: row, in: snapshot)))
            case (.delivered, .shared):
                rows.append(LiveRow(row: row, request: .notNeeded))
            case (.withdrawn, _), (.dismissed, _), (.rejected, _):
                continue
            }
        }
        return rows
    }

    /// The identifiers of pending first presents (never added), which the inherited set and the sightings track.
    static func pendingFirstPresents(_ rows: [LiveRow]) -> Set<NotificationIdentifier> {
        Set(rows.filter { $0.row.state == .pending && $0.row.added == nil }.map(\.row.identifier))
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
