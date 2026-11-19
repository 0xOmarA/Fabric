package import os

/// The signpost facade: one `OSSignposter` per log category, closed lists of interval and event names
/// (backbone 7.5).
///
/// Intervals the user can feel are also emitted on the points-of-interest category, so an Instruments
/// trace shows them on the timeline next to the frame rate. Owners add names through backbone 10.5.
/// Under `FABRIC_SIGNPOSTS=off` (`SignpostSwitch`, which the machine queue sets for every test run) every
/// signposter here is `OSSignposter.disabled`, so nothing reaches the unified log.
///
/// ```swift
/// let interval = Signposts.begin(.syncCommit)
/// defer { interval.end() }
/// ```
package enum Signposts {
    /// Process start, first frame.
    package static let launch = make(.launch)
    /// Locks, generations, handover.
    package static let ownership = make(.ownership)
    /// Store transactions.
    package static let store = make(.store)
    /// Schema steps and data jobs.
    package static let migration = make(.migration)
    /// Sync requests and batches.
    package static let sync = make(.sync)
    /// Timeline windows and layout.
    package static let timeline = make(.timeline)
    /// Intents and commands.
    package static let intents = make(.intents)
    /// Olm, Megolm, keys.
    package static let crypto = make(.crypto)
    /// Verification.
    package static let verification = make(.verification)
    /// Backup and secret storage.
    package static let backup = make(.backup)
    /// Credentials and Keychain.
    package static let identity = make(.identity)
    /// Requests and transfers.
    package static let network = make(.network)
    /// Media fetch and decode.
    package static let media = make(.media)
    /// Calls.
    package static let voip = make(.voip)
    /// Search index and queries.
    package static let search = make(.search)
    /// Ledger, poster.
    package static let notifications = make(.notifications)
    /// Push rule evaluation.
    package static let push = make(.push)
    /// Agent registration, OS events.
    package static let platform = make(.platform)
    /// Views and view models.
    package static let ui = make(.ui)
    /// Agent access.
    package static let agentAccess = make(.agentAccess)
    /// Hover (no intervals of its own today; one signposter per category).
    package static let hover = make(.hover)
    /// Main-window movement.
    package static let windowMove = make(.windowMove)
    /// The points-of-interest category for user-visible intervals.
    package static let pointsOfInterest = SignpostSwitch.process.signposter(
        subsystem: BuildIdentity.bundleIdentifier, category: .pointsOfInterest)

    /// The shared signposter for `category`: one of the instances above, so beginning an interval or
    /// emitting an event never builds a new `OSSignposter`.
    package static func signposter(for category: LogCategory) -> OSSignposter {
        switch category {
        case .launch: launch
        case .ownership: ownership
        case .store: store
        case .migration: migration
        case .sync: sync
        case .timeline: timeline
        case .intents: intents
        case .crypto: crypto
        case .verification: verification
        case .backup: backup
        case .identity: identity
        case .network: network
        case .media: media
        case .voip: voip
        case .search: search
        case .notifications: notifications
        case .push: push
        case .platform: platform
        case .ui: ui
        case .agentAccess: agentAccess
        case .hover: hover
        case .windowMove: windowMove
        }
    }

    /// Begins an interval on its category (and on points of interest when user-visible).
    package static func begin(_ interval: SignpostInterval) -> ActiveSignpost {
        let signposter = signposter(for: interval.category)
        let state = signposter.beginInterval(interval.name, id: signposter.makeSignpostID())
        let visibleState: VisibleSignpostState =
            switch interval.visibility {
            case .userVisible: .emitted(pointsOfInterest.beginInterval(interval.name, id: pointsOfInterest.makeSignpostID()))
            case .internalOnly: .notEmitted
            }
        #if DEBUG
            SignpostTap.note(.began(interval))
        #endif
        return ActiveSignpost(interval: interval, signposter: signposter, state: state, visibleState: visibleState)
    }

    /// Emits a point event on its category.
    package static func emit(_ event: SignpostEvent) {
        signposter(for: event.category).emitEvent(event.name)
    }

    /// Builds the signposter of `category` under Fabric's subsystem, `OSSignposter.disabled` when the process's
    /// `SignpostSwitch` is off (test runs); called once per category by the stored instances.
    private static func make(_ category: LogCategory) -> OSSignposter {
        make(category, switch: SignpostSwitch.process)
    }

    /// The signposter of `category` under Fabric's subsystem with the switch `setting`.
    package static func make(_ category: LogCategory, switch setting: SignpostSwitch) -> OSSignposter {
        setting.signposter(subsystem: BuildIdentity.bundleIdentifier, category: category.rawValue)
    }
}

/// An interval begun by `Signposts.begin`; `end()` closes it on every category it was begun on.
package struct ActiveSignpost: Sendable {
    /// The interval's name.
    package let interval: SignpostInterval
    /// The category signposter.
    private let signposter: OSSignposter
    /// The category interval state.
    private let state: OSSignpostIntervalState
    /// The points-of-interest interval state.
    private let visibleState: VisibleSignpostState

    /// Wraps begun interval states.
    fileprivate init(
        interval: SignpostInterval, signposter: OSSignposter, state: OSSignpostIntervalState,
        visibleState: VisibleSignpostState
    ) {
        self.interval = interval
        self.signposter = signposter
        self.state = state
        self.visibleState = visibleState
    }

    /// Ends the interval.
    package func end() {
        signposter.endInterval(interval.name, state)
        switch visibleState {
        case .emitted(let visible): Signposts.pointsOfInterest.endInterval(interval.name, visible)
        case .notEmitted: break
        }
        #if DEBUG
            SignpostTap.note(.ended(interval))
        #endif
    }
}

/// Whether an interval was also begun on points of interest.
private enum VisibleSignpostState: Sendable {
    /// Begun there with this state.
    case emitted(OSSignpostIntervalState)
    /// Not user-visible.
    case notEmitted
}

/// Whether an interval is something the user can feel.
package enum SignpostVisibility: Sendable, Equatable {
    /// Also emitted on points of interest.
    case userVisible
    /// Only on its category.
    case internalOnly
}

/// The closed list of interval names (backbone 7.5).
package enum SignpostInterval: Sendable, CaseIterable {
    /// `launch.firstFrame`.
    case launchFirstFrame
    /// `ui.apply`.
    case uiApply
    /// `timeline.window`.
    case timelineWindow
    /// `timeline.layout`.
    case timelineLayout
    /// `media.decode`.
    case mediaDecode
    /// `search.query`.
    case searchQuery
    /// `sync.request`.
    case syncRequest
    /// `sync.parse`.
    case syncParse
    /// `sync.normalize`.
    case syncNormalize
    /// `sync.prepare`.
    case syncPrepare
    /// `sync.commit`.
    case syncCommit
    /// `sync.segment`.
    case syncSegment
    /// `store.transaction`.
    case storeTransaction
    /// `store.migrationStep`.
    case storeMigrationStep
    /// `job.chunk`.
    case jobChunk
    /// `search.index`.
    case searchIndex
    /// `crypto.toDevice`.
    case cryptoToDevice
    /// `crypto.megolmBatch`.
    case cryptoMegolmBatch
    /// `crypto.olm`.
    case cryptoOlm
    /// `crypto.keyShare`.
    case cryptoKeyShare
    /// `backup.chunk`.
    case backupChunk
    /// `identity.keychain`.
    case identityKeychain
    /// `ownership.acquire`.
    case ownershipAcquire
    /// `ownership.handover`.
    case ownershipHandover
    /// `ownership.yield`.
    case ownershipYield
    /// `agent.launch`.
    case agentLaunch
    /// `notify.plan`.
    case notifyPlan
    /// `notify.post`.
    case notifyPost
    /// `notify.reconcile`.
    case notifyReconcile
    /// `notify.ring`.
    case notifyRing
    /// `net.request`.
    case netRequest
    /// `net.transfer`.
    case netTransfer
    /// `ui.roomSwitch`.
    case uiRoomSwitch
    /// `ui.keystroke`.
    case uiKeystroke
    /// `media.fetch`.
    case mediaFetch
    /// `call.setup`.
    case callSetup
    /// `richtext.parse`.
    case richtextParse
    /// `access.call`: one agent-access tool call, begin to answer (agent access 13, CR-W12-50).
    case accessCall
    /// `access.wait`: one `wait_for_events` wait.
    case accessWait
    /// `access.measure`: measuring a connecting client (agent access 3.5).
    case accessMeasure

    /// The interval name as Instruments shows it.
    package var name: StaticString {
        switch self {
        case .launchFirstFrame: "launch.firstFrame"
        case .uiApply: "ui.apply"
        case .timelineWindow: "timeline.window"
        case .timelineLayout: "timeline.layout"
        case .mediaDecode: "media.decode"
        case .searchQuery: "search.query"
        case .syncRequest: "sync.request"
        case .syncParse: "sync.parse"
        case .syncNormalize: "sync.normalize"
        case .syncPrepare: "sync.prepare"
        case .syncCommit: "sync.commit"
        case .syncSegment: "sync.segment"
        case .storeTransaction: "store.transaction"
        case .storeMigrationStep: "store.migrationStep"
        case .jobChunk: "job.chunk"
        case .searchIndex: "search.index"
        case .cryptoToDevice: "crypto.toDevice"
        case .cryptoMegolmBatch: "crypto.megolmBatch"
        case .cryptoOlm: "crypto.olm"
        case .cryptoKeyShare: "crypto.keyShare"
        case .backupChunk: "backup.chunk"
        case .identityKeychain: "identity.keychain"
        case .ownershipAcquire: "ownership.acquire"
        case .ownershipHandover: "ownership.handover"
        case .ownershipYield: "ownership.yield"
        case .agentLaunch: "agent.launch"
        case .notifyPlan: "notify.plan"
        case .notifyPost: "notify.post"
        case .notifyReconcile: "notify.reconcile"
        case .notifyRing: "notify.ring"
        case .netRequest: "net.request"
        case .netTransfer: "net.transfer"
        case .uiRoomSwitch: "ui.roomSwitch"
        case .uiKeystroke: "ui.keystroke"
        case .mediaFetch: "media.fetch"
        case .callSetup: "call.setup"
        case .richtextParse: "richtext.parse"
        case .accessCall: "access.call"
        case .accessWait: "access.wait"
        case .accessMeasure: "access.measure"
        }
    }

    /// The category the interval is emitted on.
    package var category: LogCategory {
        switch self {
        case .launchFirstFrame: .launch
        case .uiApply, .uiRoomSwitch, .uiKeystroke, .richtextParse: .ui
        case .timelineWindow, .timelineLayout: .timeline
        case .mediaDecode, .mediaFetch: .media
        case .searchQuery, .searchIndex: .search
        case .syncRequest, .syncParse, .syncNormalize, .syncPrepare, .syncCommit, .syncSegment: .sync
        case .storeTransaction: .store
        case .storeMigrationStep, .jobChunk: .migration
        case .cryptoToDevice, .cryptoMegolmBatch, .cryptoOlm, .cryptoKeyShare: .crypto
        case .backupChunk: .backup
        case .identityKeychain: .identity
        case .ownershipAcquire, .ownershipHandover, .ownershipYield: .ownership
        case .agentLaunch: .platform
        case .notifyPlan, .notifyPost, .notifyReconcile, .notifyRing: .notifications
        case .netRequest, .netTransfer: .network
        case .callSetup: .voip
        case .accessCall, .accessWait, .accessMeasure: .agentAccess
        }
    }

    /// Whether the user can feel the interval (first frame, applying a frame, opening a timeline window,
    /// switching rooms, typing, searching, setting up a call).
    package var visibility: SignpostVisibility {
        switch self {
        case .launchFirstFrame, .uiApply, .timelineWindow, .uiRoomSwitch, .uiKeystroke, .searchQuery, .callSetup:
            .userVisible
        case .timelineLayout, .mediaDecode, .syncRequest, .syncParse, .syncNormalize, .syncPrepare, .syncCommit,
            .syncSegment, .storeTransaction, .storeMigrationStep, .jobChunk, .searchIndex, .cryptoToDevice,
            .cryptoMegolmBatch, .cryptoOlm, .cryptoKeyShare, .backupChunk, .identityKeychain, .ownershipAcquire,
            .ownershipHandover, .ownershipYield, .agentLaunch, .notifyPlan, .notifyPost, .notifyReconcile, .notifyRing,
            .netRequest, .netTransfer, .mediaFetch, .richtextParse, .accessCall, .accessWait, .accessMeasure:
            .internalOnly
        }
    }
}

/// The closed list of point events (backbone 7.5).
package enum SignpostEvent: Sendable, CaseIterable {
    /// `ownership.fenced`.
    case ownershipFenced
    /// `sync.gapRecorded`.
    case syncGapRecorded
    /// `net.rateLimited`.
    case netRateLimited
    /// `net.breakerOpened`.
    case netBreakerOpened
    /// `intent.parked`.
    case intentParked
    /// `store.diskFull`.
    case storeDiskFull
    /// `notify.healthChanged`.
    case notifyHealthChanged
    /// `ui.mainThreadStall`.
    case uiMainThreadStall
    /// `access.refused`: a call refused before its body ran (agent access 13, CR-W12-50).
    case accessRefused

    /// The event name as Instruments shows it.
    package var name: StaticString {
        switch self {
        case .ownershipFenced: "ownership.fenced"
        case .syncGapRecorded: "sync.gapRecorded"
        case .netRateLimited: "net.rateLimited"
        case .netBreakerOpened: "net.breakerOpened"
        case .intentParked: "intent.parked"
        case .storeDiskFull: "store.diskFull"
        case .notifyHealthChanged: "notify.healthChanged"
        case .uiMainThreadStall: "ui.mainThreadStall"
        case .accessRefused: "access.refused"
        }
    }

    /// The category the event is emitted on.
    package var category: LogCategory {
        switch self {
        case .ownershipFenced: .ownership
        case .syncGapRecorded: .sync
        case .netRateLimited, .netBreakerOpened: .network
        case .intentParked: .intents
        case .storeDiskFull: .store
        case .notifyHealthChanged: .notifications
        case .uiMainThreadStall: .ui
        case .accessRefused: .agentAccess
        }
    }
}
