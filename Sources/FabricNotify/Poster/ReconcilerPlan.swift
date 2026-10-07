package import FabricCore

/// What one reconciler pass does, decided from the delivered list read first and the live rows' headers read second
/// (PN 1.8.3 steps 3 to 5). Pure, so every rule of the pass is a table a test can check without a presenter.
///
/// | Row | In the delivered list | Not in it |
/// |-----|-----------------------|-----------|
/// | delivered | nothing | dismissed (under `codeIdentityBoundList`, re-added silently when another build added it) |
/// | pending first present | recorded without a second add (added before a crash) | posting withheld: waits, rejected once stale; stale: added silently; otherwise added as decided |
/// | pending update or re-alert | added (replaces in place) | dismissed, never re-added (attack R1-B9) |
/// | to be added, payload unreadable | rejected `presenterRejected` (a delivered row re-added under `codeIdentityBoundList`: dismissed) | same |
///
/// Every identifier of the account's prefix the store does not list as live is removed (`D − L`): withdrawn rows,
/// leftovers of a crash, notifications of a recreated store (another store tag).
///
/// Payloads are opened only for adds, so a plan is made twice: `candidates` lists the first `addLimit` rows the
/// rules would add, the pass opens their payloads (`PresentedSnapshot.requests`), and the plan proper adds the
/// readable ones and rejects the others. A row the rules would add whose payload was not opened (beyond the
/// candidates, or decided again since the headers were read) is left for the next pass, which follows at once.
///
/// ```swift
/// let wanted = ReconcilerPlan.candidates(delivered: d, live: rows, posting: .allowed, sightings: { sightings.state(of: $0) },
///                                        list: .shared)
/// let plan = ReconcilerPlan(delivered: d, live: rows, requests: opened, posting: .allowed,
///                           sightings: { sightings.state(of: $0) }, list: .shared)
/// ```
package struct ReconcilerPlan: Sendable, Equatable {
    /// The most adds one pass gives the presenter; further pending rows wait for the next pass, which follows at once.
    package static let addLimit = 64

    /// Identifiers to remove.
    package let removals: [NotificationIdentifier]
    /// Rows the user dismissed.
    package let dismissals: [NotificationIdentifier]
    /// Pending first presents already delivered: recorded without an add.
    package let recordedWithoutAdd: [PresentedRevision]
    /// Adds to give the presenter, ring lane first, then by decision.
    package let adds: [PlannedAdd]
    /// Rows to reject.
    package let rejections: [PresentedRejection]
    /// First presents waiting for permission that are not stale yet.
    package let waiting: [NotificationIdentifier]
    /// Whether pending rows were left for the next pass by the add limit.
    package let remainder: PlanRemainder

    /// Plans a pass over `live`, adding the rows whose payloads `requests` holds at the revision read.
    package init(
        delivered: Set<NotificationIdentifier>, live: [PresentedHeader], requests: [PresentedRevision: LiveRequest], posting: PostingPermission,
        sightings: (NotificationIdentifier) -> PendingSighting, list: DeliveredListMode
    ) {
        var walk = PlanWalk(delivered: delivered, opening: .opened(requests))
        walk.visit(live, posting: posting, sightings: sightings, list: list)
        removals = delivered.subtracting(walk.listedLive).sorted { $0.rawValue < $1.rawValue }
        dismissals = walk.dismissals
        recordedWithoutAdd = walk.recorded
        adds = walk.adds
        rejections = walk.rejections
        waiting = walk.waiting
        remainder = walk.remainder
    }

    /// The rows whose payloads a pass opens: the first `addLimit` rows the rules would add, in order.
    package static func candidates(
        delivered: Set<NotificationIdentifier>, live: [PresentedHeader], posting: PostingPermission,
        sightings: (NotificationIdentifier) -> PendingSighting, list: DeliveredListMode
    ) -> [PresentedRevision] {
        var walk = PlanWalk(delivered: delivered, opening: .collecting)
        walk.visit(live, posting: posting, sightings: sightings, list: list)
        return walk.candidates
    }
}

/// One walk of the live rows through the rules of `ReconcilerPlan`.
private struct PlanWalk {
    /// The delivered list.
    let delivered: Set<NotificationIdentifier>
    /// Where the walk's adds get their payloads.
    let opening: PayloadOpening
    /// Live identifiers the delivered list holds.
    var listedLive: Set<NotificationIdentifier> = []
    /// Rows the user dismissed.
    var dismissals: [NotificationIdentifier] = []
    /// Pending first presents already delivered.
    var recorded: [PresentedRevision] = []
    /// Adds with their payloads.
    var adds: [PlannedAdd] = []
    /// Rows the rules would add, in order, while collecting.
    var candidates: [PresentedRevision] = []
    /// Rows to reject.
    var rejections: [PresentedRejection] = []
    /// Fresh first presents waiting for permission.
    var waiting: [NotificationIdentifier] = []
    /// Whether rows the rules would add were left for the next pass.
    var remainder = PlanRemainder.none

    /// Applies the rules to every row of `live`.
    mutating func visit(
        _ live: [PresentedHeader], posting: PostingPermission, sightings: (NotificationIdentifier) -> PendingSighting, list: DeliveredListMode
    ) {
        for row in live {
            let listed = delivered.contains(row.identifier)
            if listed {
                listedLive.insert(row.identifier)
            }
            switch (row.state, row.added) {
            case (.delivered, let added?):
                guard !listed else {
                    continue
                }
                switch list.relists(addedBy: added.by) {
                case .yes: add(row, style: .quiet, record: .deliveredRow, unreadable: .dismissed)
                case .no: dismissals.append(row.identifier)
                }
            case (.pending, nil):
                if listed {
                    recorded.append(row.current)
                    continue
                }
                switch (posting, sightings(row.identifier)) {
                case (.withheld, .stale):
                    rejections.append(PresentedRejection(identifier: row.identifier, reason: .notAuthorized))
                case (.withheld, .fresh):
                    waiting.append(row.identifier)
                case (.allowed, .stale):
                    add(row, style: .quiet, record: .pendingRow, unreadable: .rejected)
                case (.allowed, .fresh):
                    add(row, style: .asDecided, record: .pendingRow, unreadable: .rejected)
                }
            case (.pending, let added?):
                switch (listed, list.relists(addedBy: added.by)) {
                case (true, _): add(row, style: .asDecided, record: .pendingRow, unreadable: .rejected)
                case (false, .yes): add(row, style: .quiet, record: .pendingRow, unreadable: .rejected)
                case (false, .no): dismissals.append(row.identifier)
                }
            case (.delivered, nil):
                continue
            }
        }
    }

    /// Adds `row` when the add limit allows and its payload was opened; collects it while collecting.
    private mutating func add(_ row: PresentedHeader, style: AddStyle, record: AddRecord, unreadable: UnreadableOutcome) {
        switch opening {
        case .collecting:
            guard candidates.count < ReconcilerPlan.addLimit else {
                remainder = .more
                return
            }
            candidates.append(row.current)
        case .opened(let requests):
            guard adds.count < ReconcilerPlan.addLimit, let opened = requests[row.current] else {
                remainder = .more
                return
            }
            switch (opened, unreadable) {
            case (.request(let request), _):
                let quiet = style == .quiet
                adds.append(
                    PlannedAdd(
                        revision: row.current, request: request, sound: quiet ? .none : request.sound,
                        interruption: quiet ? .passive : request.interruption, record: record))
            case (.unreadable, .rejected):
                rejections.append(PresentedRejection(identifier: row.identifier, reason: .presenterRejected))
            case (.unreadable, .dismissed):
                dismissals.append(row.identifier)
            }
        }
    }
}

/// Where a walk's adds get their payloads.
private enum PayloadOpening {
    /// Nowhere yet: the walk lists the rows it would add.
    case collecting
    /// The payloads opened for the candidates, by the revision read.
    case opened([PresentedRevision: LiveRequest])
}

/// How an add sounds.
private enum AddStyle: Equatable {
    /// With the payload's sound and interruption.
    case asDecided
    /// Passive and silent: a stale first present, a re-add of an unlisted row.
    case quiet
}

/// What becomes of a row to be added whose payload does not open.
private enum UnreadableOutcome {
    /// Rejected `presenterRejected`.
    case rejected
    /// Dismissed: a delivered row of another build is never re-added without its payload.
    case dismissed
}

/// A live row's sealed request as the pass opened it.
package enum LiveRequest: Sendable, Equatable {
    /// The request.
    case request(PresentationRequest)
    /// The payload did not open or decode (`corruptRow`): the row is rejected so one bad row never blocks the lane.
    case unreadable
}

/// One add the pass gives the presenter.
package struct PlannedAdd: Sendable, Equatable {
    /// The row and the revision added.
    package let revision: PresentedRevision
    /// The ledger's request.
    package let request: PresentationRequest
    /// The sound decided for this add.
    package let sound: NotificationSound
    /// The interruption decided for this add.
    package let interruption: Interruption
    /// How the add is recorded.
    package let record: AddRecord
}

/// How a completed add is recorded (PN 1.8.3 step 6).
package enum AddRecord: Sendable, Equatable {
    /// A pending row becomes `delivered` at the added revision.
    case pendingRow
    /// A delivered row another build added is re-added under `codeIdentityBoundList`: its add record names this
    /// build (PN 1.8.5).
    case deliveredRow
}

/// A row at one revision.
package struct PresentedRevision: Sendable, Hashable {
    /// The identifier.
    package let identifier: NotificationIdentifier
    /// The revision.
    package let revision: Int64

    /// A revision from its parts.
    package init(identifier: NotificationIdentifier, revision: Int64) {
        self.identifier = identifier
        self.revision = revision
    }
}

/// Whether a pass left pending rows behind.
package enum PlanRemainder: Sendable, Equatable {
    /// Every pending row was handled.
    case none
    /// The add limit left rows for the next pass.
    case more
}

/// Whether a first present is stale (PN 1.8.3): this instance first saw it pending more than 120 s of awake time
/// ago, or it was already pending when the instance started.
package enum PendingSighting: Sendable, Equatable {
    /// Seen within the last 120 s of awake time by this instance.
    case fresh
    /// Older, or inherited.
    case stale
}

/// Whether the delivered list survives a rebuild (PN 0.3 W0-6 (b), 1.8.5).
package enum DeliveredListMode: Sendable, Equatable {
    /// One list for every build of the bundle (the primary branch, F-PN21): an unlisted delivered row is a
    /// dismissal.
    case shared
    /// A new build lists nothing of the previous one: a delivered row another build added and the list lacks is
    /// re-added silently instead of being marked dismissed; the old copy becomes a residual orphan.
    case codeIdentityBoundList

    /// Whether a row that the list lacks, added by `adder`, is re-added rather than dismissed.
    func relists(addedBy adder: AddingBuild) -> Relisting {
        switch (self, adder) {
        case (.shared, _), (.codeIdentityBoundList, .thisBuild): .no
        case (.codeIdentityBoundList, .anotherBuild): .yes
        }
    }
}

/// Whether an unlisted row is re-added.
enum Relisting {
    /// Re-added silently.
    case yes
    /// Not re-added: a dismissal.
    case no
}

/// The `FabricBuildID` of the running process, recorded as `notify_presented.added_build` with every add
/// (PN 1.8.2, 0.3 W0-6).
package struct BuildStamp: Sendable, Hashable {
    /// The build ID's bytes.
    package let bytes: [UInt8]

    /// A stamp of `bytes`.
    package init(bytes: [UInt8]) {
        self.bytes = bytes
    }
}
