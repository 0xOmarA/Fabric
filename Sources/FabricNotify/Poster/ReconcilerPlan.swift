package import FabricCore

/// What one reconciler pass does, decided from the delivered list read first and the store snapshot read second
/// (PN 1.8.3 steps 3 to 5). Pure, so every rule of the pass is a table a test can check without a presenter.
///
/// | Row | In the delivered list | Not in it |
/// |-----|-----------------------|-----------|
/// | delivered | nothing | dismissed (under `codeIdentityBoundList`, re-added silently when another build added it) |
/// | pending first present | recorded without a second add (added before a crash) | posting withheld: waits, rejected once stale; stale: added silently; otherwise added as decided |
/// | pending update or re-alert | added (replaces in place) | dismissed, never re-added (attack R1-B9) |
/// | pending, payload unreadable | rejected `presenterRejected` | rejected `presenterRejected` |
///
/// Every identifier of the account's prefix the store does not list as live is removed (`D − L`): withdrawn rows,
/// leftovers of a crash, notifications of a recreated store (another store tag).
///
/// ```swift
/// let plan = ReconcilerPlan(delivered: d, live: rows, posting: .allowed, sightings: { sightings.state(of: $0) },
///                           list: .shared, build: build)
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

    /// Plans a pass.
    package init(
        delivered: Set<NotificationIdentifier>, live: [LiveRow], posting: PostingPermission,
        sightings: (NotificationIdentifier) -> PendingSighting, list: DeliveredListMode, build: BuildStamp
    ) {
        let liveIdentifiers = Set(live.map(\.row.identifier))
        removals = delivered.subtracting(liveIdentifiers).sorted { $0.rawValue < $1.rawValue }
        var dismissals: [NotificationIdentifier] = []
        var recorded: [PresentedRevision] = []
        var adds: [PlannedAdd] = []
        var rejections: [PresentedRejection] = []
        var waiting: [NotificationIdentifier] = []
        var remainder = PlanRemainder.none
        for live in live {
            let row = live.row
            let listed = delivered.contains(row.identifier)
            let revision = PresentedRevision(identifier: row.identifier, revision: row.revision)
            switch (row.state, row.added, live.request) {
            case (.delivered, let added?, let request):
                guard !listed else {
                    continue
                }
                switch (list.relists(addedBy: added, running: build), request) {
                case (.yes, .request(let request)) where adds.count < Self.addLimit:
                    adds.append(PlannedAdd(revision: revision, request: request, sound: .none, interruption: .passive, record: .deliveredRow))
                case (.yes, .request):
                    remainder = .more
                case (.yes, .unreadable), (.yes, .notNeeded), (.no, _):
                    dismissals.append(row.identifier)
                }
            case (.pending, _, .unreadable), (.pending, _, .notNeeded):
                rejections.append(PresentedRejection(identifier: row.identifier, reason: .presenterRejected))
            case (.pending, nil, .request(let request)):
                if listed {
                    recorded.append(revision)
                    continue
                }
                switch (posting, sightings(row.identifier)) {
                case (.withheld, .stale):
                    rejections.append(PresentedRejection(identifier: row.identifier, reason: .notAuthorized))
                case (.withheld, .fresh):
                    waiting.append(row.identifier)
                case (.allowed, let sighting):
                    guard adds.count < Self.addLimit else {
                        remainder = .more
                        continue
                    }
                    switch sighting {
                    case .stale: adds.append(PlannedAdd(revision: revision, request: request, sound: .none, interruption: .passive, record: .pendingRow))
                    case .fresh:
                        adds.append(
                            PlannedAdd(revision: revision, request: request, sound: request.sound, interruption: request.interruption, record: .pendingRow))
                    }
                }
            case (.pending, let added?, .request(let request)):
                switch (listed, list.relists(addedBy: added, running: build)) {
                case (true, _), (false, .yes):
                    guard adds.count < Self.addLimit else {
                        remainder = .more
                        continue
                    }
                    let quiet = !listed
                    adds.append(
                        PlannedAdd(
                            revision: revision, request: request, sound: quiet ? .none : request.sound,
                            interruption: quiet ? .passive : request.interruption, record: .pendingRow))
                case (false, .no):
                    dismissals.append(row.identifier)
                }
            case (.delivered, nil, _), (.withdrawn, _, _), (.dismissed, _, _), (.rejected, _, _):
                continue
            }
        }
        self.dismissals = dismissals
        recordedWithoutAdd = recorded
        self.adds = adds
        self.rejections = rejections
        self.waiting = waiting
        self.remainder = remainder
    }
}

/// One live row of the snapshot with its decoded request.
package struct LiveRow: Sendable, Equatable {
    /// The row.
    package let row: PresentedRow
    /// Its request.
    package let request: LiveRequest

    /// A live row from its parts.
    package init(row: PresentedRow, request: LiveRequest) {
        self.row = row
        self.request = request
    }
}

/// A live row's sealed request as the snapshot read it.
package enum LiveRequest: Sendable, Equatable {
    /// The request.
    case request(PresentationRequest)
    /// The payload did not open or decode (`corruptRow`): the row is rejected so one bad row never blocks the lane.
    case unreadable
    /// Not opened: a delivered row under the shared list is never re-added, so the pass does not pay for its
    /// payload (pending rows are always opened).
    case notNeeded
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

    /// Whether a row added by `addedBy` that the list lacks is re-added rather than dismissed.
    func relists(addedBy added: PresentedAdd, running build: BuildStamp) -> Relisting {
        switch self {
        case .shared: .no
        case .codeIdentityBoundList: added.build == build.bytes ? .no : .yes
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
