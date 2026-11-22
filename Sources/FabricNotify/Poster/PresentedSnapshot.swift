internal import FabricCore
internal import FabricStore
internal import os

/// The reconciler's store reads (PN 1.8.3 step 2).
///
/// `scan` reads `L`, every row the OS should show (`pending` or `delivered`), in one snapshot after the delivered
/// list returned, and compares it with that list as it reads (`LiveScan`): row headers only, a page of `pageSize`
/// rows per query, the live rows in identifier order (the primary key's, so SQLite sorts nothing and the delivered
/// list, sorted the same way, is met in step) and then the pending rows of each lane in decision order through
/// `notify_presented_pending`. During a large catch-up `L` holds tens of thousands of rows; copying every sealed
/// payload, then every header with its identifier string, and sorting them on every pass is what pushed the agent's
/// footprint past its budget (BB 9.1, BB-A22), although one pass adds at most `ReconcilerPlan.addLimit`.
///
/// `open` then reads the payloads of the planned adds only, in a second snapshot, and uses a payload only while its
/// row still has the state and revision `L` read: every decision changes the revision, so that payload is the one
/// `L` held, and the adds remain rows of `L` (attack R1-IC-04). A row a decision changed in between is left to the
/// next pass, which follows at once.
enum PresentedSnapshot {
    /// The rows each query reads.
    static let pageSize: Int64 = 256

    /// `L` compared with `delivered`, the identifiers of first presents keyed under `prefix`. The rows of the page held
    /// count in `census`'s `notify.liveScanRows` (backbone 6.4, a count of rows in a held-amount meter): one page at most,
    /// whatever `L` holds. Each page replaces the one before in the meter, and the last is released when `page` goes
    /// with the scan (`HeldAmount` releases in its deinit, also when a query throws).
    static func scan(
        _ delivered: DeliveredList, list: DeliveredListMode, build: BuildStamp, under prefix: String, in snapshot: borrowing ReadTransaction,
        census: ResourceCensus = .standalone()
    ) throws(StoreFailure) -> LiveSummary {
        let page = HeldAmount(in: census.heldBytes(CensusName("notify.liveScanRows")))
        var scan = LiveScan(delivered: delivered, list: list)
        var live = try snapshot.query(LivePage.first, Parameters(build.bytes, pageSize))
        while true {
            page.holds(live.count)
            for row in live {
                scan.consumeLive(row)
            }
            guard live.count == pageSize, let last = live.last else {
                break
            }
            live = try snapshot.query(LiveNextPage.after, Parameters(build.bytes, last.identifier.rawValue, pageSize))
        }
        try consumePendingRows(into: &scan, build: build, under: prefix, in: snapshot, page: page)
        return scan.finish()
    }

    /// The pending first presents a new reconciler instance inherits (PN 1.3.5), keyed under `prefix`, in pass order.
    /// Only the pending rows are read: the delivered rows, which a pass compares with the delivered list, play no part
    /// in what is inherited, and during a large catch-up they are tens of thousands that a new owner would otherwise
    /// read before it owns (backbone 9.1 handover). Its pages count in `notify.liveScanRows` as `scan`'s do.
    static func inheritedFirstPresents(
        list: DeliveredListMode, build: BuildStamp, under prefix: String, in snapshot: borrowing ReadTransaction,
        census: ResourceCensus = .standalone()
    ) throws(StoreFailure) -> [FirstPresent] {
        var scan = LiveScan(delivered: .empty, list: list)
        let page = HeldAmount(in: census.heldBytes(CensusName("notify.liveScanRows")))
        try consumePendingRows(into: &scan, build: build, under: prefix, in: snapshot, page: page)
        return scan.finish().firstPresents
    }

    /// Feeds `scan` every pending row, ring lane first, each lane in decision order through
    /// `notify_presented_pending`, a page at a time.
    private static func consumePendingRows(
        into scan: inout LiveScan, build: BuildStamp, under prefix: String, in snapshot: borrowing ReadTransaction, page: HeldAmount
    ) throws(StoreFailure) {
        for lane in [PresentLane.ringing, .messages] {
            var pending = try snapshot.query(PendingPage.first, Parameters(build.bytes, lane, pageSize))
            while true {
                page.holds(pending.count)
                for row in pending {
                    scan.consumePending(row, lane: lane, under: prefix)
                }
                guard pending.count == pageSize, let last = pending.last else {
                    break
                }
                pending = try snapshot.query(
                    PendingNextPage.after, Parameters(build.bytes, lane, last.decisionSeq, last.identifier.rawValue, pageSize))
            }
        }
    }

    /// Whether any row is pending (the stall clock of a failing presenter runs only then).
    static func hasPending(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PendingRows {
        try snapshot.query(PendingPresence.any, NoBindings()).first == 1 ? .pending : .nonePending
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
                let isDirect = try Self.isDirectMessage(request, in: snapshot)
                opened.ready.append(OpenedAdd(add, request: request, isDirect: isDirect))
            case .unreadable:
                switch add.record {
                case .pendingRow: opened.rejections.append(PresentedRejection(identifier: identifier, reason: .presenterRejected))
                case .deliveredRow: opened.dismissals.append(identifier)
                }
            }
        }
        return opened
    }

    /// Resolves the current account's room kind even for an older payload. Hidden previews have no room title.
    private static func isDirectMessage(_ request: PresentationRequest, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        guard request.category.usesMessageTitle, let room = request.group.room else { return false }
        if case .activity = request.text { return false }
        return try EventReads.isDirect(room: room, in: snapshot)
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

/// Whether any presented row is pending, through `notify_presented_pending`.
private enum PendingPresence: StoreQuery {
    /// One row, `1` when a row is pending.
    case any

    /// No parameters.
    typealias Bindings = NoBindings
    /// The flag.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        "SELECT EXISTS (SELECT 1 FROM notify_presented WHERE state = 1)"
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}
