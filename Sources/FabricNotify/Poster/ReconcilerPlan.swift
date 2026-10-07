package import FabricCore

/// What one reconciler pass does, decided from the delivered list read first and the store snapshot read second
/// (PN 1.8.3 steps 3 to 5). Pure, so every rule of the pass is a table a test can check without a presenter.
///
/// | Row | In the delivered list | Not in it |
/// |-----|-----------------------|-----------|
/// | delivered | nothing | dismissed (under `codeIdentityBoundList`, re-added silently when another build added it) |
/// | pending first present | recorded without a second add (added before a crash) | posting withheld: waits, rejected once stale; stale: added silently; otherwise added as decided |
/// | pending update or re-alert | added (replaces in place) | dismissed, never re-added (attack R1-B9) |
///
/// The plan reads row headers only (`LiveRow`): an add names the revision and how it sounds, and the pass opens the
/// payloads of the planned adds afterwards (`PresentedSnapshot.open`), so a pass over thousands of live rows opens
/// at most `addLimit` payloads. A payload that does not open or decode costs only its row: a pending row is
/// rejected `presenterRejected`, a delivered row being re-added is dismissed.
///
/// Every identifier of the account's prefix the store does not list as live is removed (`D − L`): withdrawn rows,
/// leftovers of a crash, notifications of a recreated store (another store tag).
///
/// ```swift
/// let plan = ReconcilerPlan(delivered: d, live: rows, posting: .allowed, sightings: { sightings.state(of: $0) },
///                           list: .shared)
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
        sightings: (NotificationIdentifier) -> PendingSighting, list: DeliveredListMode
    ) {
        var unlisted = delivered
        var dismissals: [NotificationIdentifier] = []
        var recorded: [PresentedRevision] = []
        var adds: [PlannedAdd] = []
        var rejections: [PresentedRejection] = []
        var waiting: [NotificationIdentifier] = []
        var remainder = PlanRemainder.none
        for row in live {
            let listed = unlisted.remove(row.identifier) != nil
            let revision = PresentedRevision(identifier: row.identifier, revision: row.revision)
            switch (row.state, row.addition) {
            case (.delivered, .added(let build)):
                guard !listed else {
                    continue
                }
                switch list.relists(addedBy: build) {
                case .yes where adds.count < Self.addLimit:
                    adds.append(PlannedAdd(revision: revision, voice: .quiet, record: .deliveredRow))
                case .yes:
                    remainder = .more
                case .no:
                    dismissals.append(row.identifier)
                }
            case (.pending, .never):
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
                    case .stale: adds.append(PlannedAdd(revision: revision, voice: .quiet, record: .pendingRow))
                    case .fresh: adds.append(PlannedAdd(revision: revision, voice: .asDecided, record: .pendingRow))
                    }
                }
            case (.pending, .added(let build)):
                switch (listed, list.relists(addedBy: build)) {
                case (true, _), (false, .yes):
                    guard adds.count < Self.addLimit else {
                        remainder = .more
                        continue
                    }
                    adds.append(PlannedAdd(revision: revision, voice: listed ? .asDecided : .quiet, record: .pendingRow))
                case (false, .no):
                    dismissals.append(row.identifier)
                }
            case (.delivered, .never):
                continue
            }
        }
        removals = unlisted.sorted { $0.rawValue < $1.rawValue }
        self.dismissals = dismissals
        recordedWithoutAdd = recorded
        self.adds = adds
        self.rejections = rejections
        self.waiting = waiting
        self.remainder = remainder
    }
}

/// One add the plan decided, before its payload is opened.
package struct PlannedAdd: Sendable, Equatable {
    /// The row and the revision to add.
    package let revision: PresentedRevision
    /// How the add sounds.
    package let voice: AddVoice
    /// How the add is recorded.
    package let record: AddRecord
}

/// How an add sounds (PN 1.8.3 step 5).
package enum AddVoice: Sendable, Equatable {
    /// With the payload's sound and interruption: a fresh first present, or an update of a listed notification
    /// (whose payload the ledger already made silent and passive, and a ring re-alert's carries the ring sound).
    case asDecided
    /// Silent and `.passive`: a stale first present, or a re-add the user never saw go away.
    case quiet
}

/// One planned add with its opened request: what the pass gives the presenter.
struct OpenedAdd: Sendable {
    /// The row and the revision added.
    let revision: PresentedRevision
    /// The ledger's request.
    let request: PresentationRequest
    /// How the add is recorded.
    let record: AddRecord
    /// The add's sound.
    var sound: NotificationSound {
        switch voice {
        case .asDecided: request.sound
        case .quiet: .none
        }
    }
    /// The add's interruption.
    var interruption: Interruption {
        switch voice {
        case .asDecided: request.interruption
        case .quiet: .passive
        }
    }
    /// How the add sounds.
    private let voice: AddVoice

    /// `planned` with the request its payload holds.
    init(_ planned: PlannedAdd, request: PresentationRequest) {
        revision = planned.revision
        self.request = request
        record = planned.record
        voice = planned.voice
    }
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

    /// Whether a row added by `build` that the list lacks is re-added rather than dismissed.
    func relists(addedBy build: AddingBuild) -> Relisting {
        switch (self, build) {
        case (.shared, _), (.codeIdentityBoundList, .running): .no
        case (.codeIdentityBoundList, .another): .yes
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
