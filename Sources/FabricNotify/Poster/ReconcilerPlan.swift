package import FabricCore
package import FabricStore

/// What one reconciler pass does, decided from the delivered list read first and the store snapshot read second
/// (PN 1.8.3 steps 3 to 5). Pure, so every rule of the pass is a table a test can check without a presenter.
///
/// | Row | In the delivered list | Not in it |
/// |-----|-----------------------|-----------|
/// | delivered | nothing | dismissed (under `codeIdentityBoundList`, re-added silently when another build added it) |
/// | pending first present | at revision 1 recorded without a second add (added before a crash); at a later revision added again quietly (the OS may show an older one) | posting withheld: waits, rejected once stale; stale: added silently; otherwise added as decided |
/// | pending update or re-alert | added in place (quietly in the message lane; a ring re-alert as decided) | dismissed, never re-added (attack R1-B9) |
///
/// The plan works on what `LiveScan` kept of `L` (PresentedSnapshot.scan): an add names the revision and how it
/// sounds, and the pass opens the payloads of the planned adds afterwards (`PresentedSnapshot.open`), so a pass over
/// thousands of live rows opens at most `addLimit` payloads. A payload that does not open or decode costs only its
/// row: a pending row is rejected `presenterRejected`, a delivered row being re-added is dismissed. The scan keeps the
/// first `addLimit` adds under either answer of the permission and the keys of the pending first presents, so the
/// plan is made after the permission is read without holding a header per live row (BB 9.1, BB-A22).
///
/// Every identifier of the account's prefix the store does not list as live is removed (`D − L`): withdrawn rows,
/// leftovers of a crash, notifications of a recreated store (another store tag).
///
/// ```swift
/// let plan = try ReconcilerPlan(summary: summary, posting: .allowed, sightings: { sightings.state(of: $0, at: now) },
///                               under: NotificationIdentifier.accountPrefix(account))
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

    /// Plans a pass from `summary` (what the scan of `L` against `D` decided) under `posting`, deciding first
    /// presents by `sightings`; throws only when an identifier cannot be spelled out from its key, a broken invariant
    /// of the ledger's encoder.
    package init(
        summary: LiveSummary, posting: PostingPermission, sightings: (PresentedKey) -> PendingSighting, under prefix: String
    ) throws(StoreFailure) {
        var rejections: [PresentedRejection] = []
        var waiting: [NotificationIdentifier] = []
        let run: AddRun
        switch posting {
        case .allowed:
            run = summary.addsIfAllowed
        case .withheld:
            run = summary.addsIfWithheld
            for firstPresent in summary.firstPresents where firstPresent.listing == .unlisted {
                switch sightings(firstPresent.key) {
                case .stale:
                    rejections.append(PresentedRejection(identifier: try firstPresent.key.identifier(under: prefix), reason: .notAuthorized))
                case .fresh:
                    waiting.append(try firstPresent.key.identifier(under: prefix))
                }
            }
        }
        removals = summary.unlisted
        dismissals = summary.dismissed
        recordedWithoutAdd = summary.recordedWithoutAdd
        adds = run.adds.map { add in
            let voice: AddVoice
            switch add.voice {
            case .fixed(let fixed): voice = fixed
            case .firstPresent(let key): voice = sightings(key) == .stale ? .quiet : .asDecided
            }
            return PlannedAdd(revision: add.revision, voice: voice, record: add.record)
        }
        self.rejections = rejections
        self.waiting = waiting
        remainder = run.remainder
    }

    /// The plan without the revisions in `recording`, which an earlier pass added (or found delivered) and whose record
    /// has not committed yet: that pass records them, so this one neither adds nor records them, nor rejects their rows.
    /// A newer revision of the same row stays: it is a change the earlier add did not show.
    package func leaving(_ recording: Set<PresentedRevision>) -> ReconcilerPlan {
        guard !recording.isEmpty else {
            return self
        }
        let identifiers = Set(recording.map(\.identifier))
        return ReconcilerPlan(
            removals: removals, dismissals: dismissals, recordedWithoutAdd: recordedWithoutAdd.filter { !recording.contains($0) },
            adds: adds.filter { !recording.contains($0.revision) }, rejections: rejections.filter { !identifiers.contains($0.identifier) },
            waiting: waiting, remainder: remainder)
    }

    /// A plan from its parts.
    private init(
        removals: [NotificationIdentifier], dismissals: [NotificationIdentifier], recordedWithoutAdd: [PresentedRevision], adds: [PlannedAdd],
        rejections: [PresentedRejection], waiting: [NotificationIdentifier], remainder: PlanRemainder
    ) {
        self.removals = removals
        self.dismissals = dismissals
        self.recordedWithoutAdd = recordedWithoutAdd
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
    /// With the payload's sound and interruption: a fresh first present, or a later revision of a listed ring-lane row
    /// (a ring re-alert carries the ring sound).
    case asDecided
    /// Silent and `.passive`: a stale first present, a re-add the user never saw go away, or a later revision of a
    /// listed message-lane row, whose one alert the user already had.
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
