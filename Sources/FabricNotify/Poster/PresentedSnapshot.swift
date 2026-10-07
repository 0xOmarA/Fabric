internal import FabricCore
internal import FabricStore
internal import os

/// The reconciler's store reads (PN 1.8.3 step 2).
///
/// `live` reads `L`, every row the OS should show (`pending` or `delivered`), ring lane first, then by decision, in
/// one snapshot after the delivered list returned. It reads row headers only: during a large catch-up `L` holds
/// thousands of rows, and copying every sealed payload and opening every pending one on every pass is what pushed
/// the agent's footprint past its budget (BB 9.1, BB-A22), although one pass adds at most `ReconcilerPlan.addLimit`.
///
/// `open` then reads the payloads of the planned adds only, in a second snapshot, and uses a payload only while its
/// row still has the state and revision `L` read: every decision changes the revision, so that payload is the one
/// `L` held, and the adds remain rows of `L` (attack R1-IC-04). A row a decision changed in between is left to the
/// next pass, which follows at once.
enum PresentedSnapshot {
    /// The live rows' headers.
    static func live(build: BuildStamp, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [LiveRow] {
        try snapshot.query(LiveRowQuery.all, build.bytes)
    }

    /// The identifiers of pending first presents (never added), which the inherited set and the sightings track.
    static func pendingFirstPresents(_ rows: [LiveRow]) -> Set<NotificationIdentifier> {
        Set(rows.filter { $0.state == .pending && $0.addition == .never }.map(\.identifier))
    }

    /// Opens the payloads of `adds`, in order. Only a corrupt payload costs its row (one bad row never blocks the
    /// lane); every other failure (a locked sealing key, I/O) propagates.
    static func open(_ adds: [PlannedAdd], in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> OpenedAdds {
        var opened = OpenedAdds()
        for add in adds {
            let identifier = add.revision.identifier
            guard let row = try snapshot.query(PresentedQuery.byIdentifier, identifier.rawValue).first, row.revision == add.revision.revision,
                row.state == add.record.state
            else {
                opened.remainder = .more
                continue
            }
            switch try request(of: row, in: snapshot) {
            case .request(let request):
                opened.ready.append(OpenedAdd(add, request: request))
            case .unreadable:
                switch add.record {
                case .pendingRow: opened.rejections.append(PresentedRejection(identifier: identifier, reason: .presenterRejected))
                case .deliveredRow: opened.dismissals.append(identifier)
                }
            }
        }
        return opened
    }

    /// One row's request; only a corrupt or missing payload is `unreadable`.
    private static func request(of row: PresentedRow, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PayloadRead {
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

/// The payloads `PresentedSnapshot.open` read for one pass's planned adds.
struct OpenedAdds: Sendable {
    /// The adds whose payloads opened, in plan order.
    var ready: [OpenedAdd] = []
    /// Pending rows whose payloads do not open or decode.
    var rejections: [PresentedRejection] = []
    /// Delivered rows being re-added whose payloads do not open or decode: dismissed, never re-added.
    var dismissals: [NotificationIdentifier] = []
    /// `.more` when a decision changed a planned row after `L` was read, so the next pass follows at once.
    var remainder = PlanRemainder.none
}

/// The state a planned add's row must still have when its payload is opened.
extension AddRecord {
    /// `pending` for a pending row's add, `delivered` for a re-add.
    fileprivate var state: PresentedState {
        switch self {
        case .pendingRow: .pending
        case .deliveredRow: .delivered
        }
    }
}

/// One payload as `open` read it.
private enum PayloadRead {
    /// The request.
    case request(PresentationRequest)
    /// The payload did not open or decode (`corruptRow`).
    case unreadable
}
