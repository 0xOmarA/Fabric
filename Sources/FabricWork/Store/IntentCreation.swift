package import FabricCore
internal import FabricJSON
package import FabricStore

/// Creates intents inside a fenced transaction: command handlers at import, projections in a batch, and kinds
/// that start other kinds (backbone 4.1, 4.2).
///
/// A kind with a connectivity bound starts it at `IntentWallTime.reading`, the import's moment, when the creation runs inside
/// an import; otherwise the engine starts it when it first looks (`IntentBound`).
///
/// Creation is idempotent: a row with the same intent ID, or a live row (not failed or cancelled) with the same
/// idempotency key, makes it a no-op that reports the existing row, so the same live work is never queued twice
/// while a terminal row never blocks its successor (`intent_live_key`, attack R3-INTEGRITY-06).
///
/// ```swift
/// let creator = IntentCreator(kinds: registry)
/// let created = try creator.insert(NewIntent<SendKind>(command: imported, payload: payload), in: &txn)
/// ```
package struct IntentCreator: Sendable {
    /// The registered kinds; only registered kinds can be created.
    private let kinds: IntentKindRegistry

    /// A creator over the runtime's registry.
    package init(kinds: IntentKindRegistry) {
        self.kinds = kinds
    }

    /// Whether intents of `Kind` can be created here: a composition that runs work another composition starts (a decryption
    /// that may start a backup fetch) asks first rather than fail where the kind is not registered.
    package func registers<Kind: IntentKind>(_ kind: Kind.Type) -> Bool {
        kinds.kind(Kind.id) != nil
    }

    /// Inserts a new intent unless the same work is already live. `transmission` says whether an intent whose first
    /// step is a remote step with frozen bytes is tracked from its creation (`IntentTransmission` written `clear`), so a
    /// cancel can remove it while none of its request has left this Mac; untracked, such an intent counts as possibly
    /// sent from the start, as a step entered from an editable one does not.
    package func insert<Kind: IntentKind>(_ new: NewIntent<Kind>, transmission: CreationTransmission = .untracked, in txn: inout WriteTransaction)
        throws(StoreFailure) -> IntentInsertion
    {
        guard let registered = kinds.kind(Kind.id) else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "intent kind \(Kind.id) is not registered"))
        }
        if case .found = try IntentRecords.header(of: new.id, in: txn) {
            return .alreadyPresent(new.id)
        }
        if let holder = try txn.query(IntentLiveKeyQuery.holder, new.key.bytes).first {
            return .alreadyLive(try Self.intentID(holder))
        }
        let lane = try registered.behaviour.lane(of: ErasedPayload(value: new.payload))
        guard Kind.permittedLanes.contains(lane.kind) else {
            throw .constraint(
                ConstraintName(kind: .storeInvariant, detail: "intent kind \(Kind.id) used an undeclared lane"))
        }
        let position: Int64? =
            switch lane {
            case .independent: nil
            case .serial(let key): try Self.position(after: Self.tail(of: key.encoded, in: txn))
            }
        let dependencyPark = try writeDependencies(new, in: &txn)
        let sealed = try IntentWrites.seal(source: new.source, payload: new.payload.jsonValue(), for: new.id, in: txn)
        let storedLane: StoredLane =
            switch (lane.storedText, position) {
            case (.some(let text), .some(let seq)): .serial(text: text, position: seq)
            default: .independent
            }
        let bound = registered.behaviour.connectivityBound(of: storedLane)
        // A person's act an older or another build wrote (it may be days old): held for the person at once, never sent
        // by itself (U-A-1); a notice of the moment is past its bound at once.
        let olderVersion = IntentWallTime.writtenInOlderVersion
        let initialPark: ParkReason? =
            if dependencyPark == nil, olderVersion, case .hold? = bound { .noConnection } else { dependencyPark }
        try txn.execute(
            IntentInsertStatement.insert,
            Parameters(
                new.id.bytes, Kind.id.rawValue, new.key.bytes, lane.storedText, position,
                initialPark.map { _ in IntentState.parked } ?? .pending, Kind.initialStep.rawValue,
                registered.versions.written(new.payload.writtenPayloadVersion).value, sealed, initialPark.map { StoredReasonText.text($0.jsonValue()) },
                new.trace),
            effect: IntentWrites.visibleEffect(storedLane))
        if let bound, let now = IntentWallTime.reading {
            let mark: IntentBoundMark =
                if olderVersion { .writtenInOlderVersion(at: now, waited: bound.isDrop ? bound.length : .zero) } else { .act(at: now) }
            try IntentBound.set(mark, for: new.id, in: &txn)
        }
        if case .trackedFromCreation = transmission, registered.behaviour.editability(atStep: Kind.initialStep.rawValue) == .bytesFrozen,
            case .remote? = registered.behaviour.placement(ofStep: Kind.initialStep.rawValue)
        {
            try IntentTransmission.set(.clear, for: new.id, in: &txn)
        }
        return .inserted(new.id)
    }

    /// Gives `id` the mark of `source`'s bound, when `source` has one: a send another intent queues for the person (a new
    /// chat's first message) keeps the wait of the person's act, not the moment the chat came to exist.
    package func inheritBound(of source: IntentID, to id: IntentID, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard let mark = try IntentBound.mark(of: source, in: txn) else {
            return
        }
        try IntentBound.set(mark, for: id, in: &txn)
    }

    /// Starts the bound of the live intent `id` again at the import's moment (`IntentWallTime.reading`): a newer state of
    /// the same notice was announced to an intent already queued. Outside an import it does nothing, and the engine
    /// keeps the instant it has.
    package func renewBound(of id: IntentID, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard let now = IntentWallTime.reading else {
            return
        }
        try IntentBound.set(.act(at: now), for: id, in: &txn)
    }

    /// Writes the dependency rows; returns the park reason when a `mustSucceedFirst` target already failed.
    /// A target with no row has finished (succeeded and deleted, or cancelled) and needs no row, as does a
    /// target that already completed what the dependency waits for.
    private func writeDependencies<Kind: IntentKind>(_ new: NewIntent<Kind>, in txn: inout WriteTransaction)
        throws(StoreFailure) -> ParkReason?
    {
        let waits = try new.dependencies.map { dependency throws(StoreFailure) -> PendingDependency? in
            guard case .found(let target) = try IntentRecords.header(of: dependency.target, in: txn) else {
                return nil
            }
            switch (target.state, dependency.kind) {
            case (.succeeded, _), (.cancelled, _), (.failed, .mustAttemptFirst):
                return nil
            case (.failed, .mustSucceedFirst), (.pending, _), (.awaitingObservation, _), (.parked, _):
                return PendingDependency(dependency: dependency, targetState: target.state)
            }
        }.compactMap { $0 }
        for wait in waits {
            try txn.execute(
                DependencyInsertStatement.insert,
                Parameters(new.id.bytes, wait.dependency.target.bytes, wait.dependency.kind), effect: .bookkeeping)
        }
        return waits.first { $0.targetState == .failed }.map { ParkReason.dependencyFailed($0.dependency.target) }
    }

    /// The position a lane gives its first intent.
    private static let firstLanePosition: Int64 = 1

    /// The highest position in use in a lane, nil when the lane holds no intent.
    private static func tail(of lane: String, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Int64? {
        try txn.query(IntentLaneTailQuery.tail, lane).first
    }

    /// The position after a lane's tail, or the first position of an empty lane.
    ///
    /// Positions grow by one per intent, so a tail at `Int64.max` cannot come from Fabric's own writes: it is
    /// reported as a corrupt row rather than wrapping or trapping.
    private static func position(after tail: Int64?) throws(StoreFailure) -> Int64 {
        guard let tail else {
            return firstLanePosition
        }
        switch tail.addingReportingOverflow(1) {
        case (let next, false):
            return next
        case (_, true):
            throw .corruptRow(RowLocation(module: WorkModule.id, column: "lane_seq", defect: .outOfRange))
        }
    }

    /// Validates stored intent ID bytes.
    private static func intentID(_ bytes: [UInt8]) throws(StoreFailure) -> IntentID {
        do {
            return try IntentID(bytes: bytes)
        } catch {
            throw .corruptRow(RowLocation(module: WorkModule.id, column: "intent_id", defect: .outOfRange))
        }
    }
}

/// A new intent of one kind (backbone 4.2).
package struct NewIntent<Kind: IntentKind>: Sendable {
    /// The intent's identity.
    package let id: IntentID
    /// The first payload.
    package let payload: Kind.Payload
    /// The kind-scoped natural key.
    package let key: IdempotencyKey
    /// Where the intent comes from.
    package let source: IntentSource
    /// The intents it waits for.
    package let dependencies: [IntentDependency]
    /// The trace carried by its commits and requests.
    package let trace: TraceID

    /// A new intent from its parts.
    package init(
        id: IntentID, payload: Kind.Payload, key: IdempotencyKey, source: IntentSource,
        dependencies: [IntentDependency], trace: TraceID
    ) {
        self.id = id
        self.payload = payload
        self.key = key
        self.source = source
        self.dependencies = dependencies
        self.trace = trace
    }

    /// The intent a command handler creates for an imported command: it takes the command's ID and trace, keeps
    /// its origin as the intent's source (backbone 4.3), and uses the command ID as its natural key unless the
    /// kind coalesces by another key.
    package init(
        command: ImportedCommandContext, payload: Kind.Payload, key: IdempotencyKey? = nil,
        dependencies: [IntentDependency] = []
    ) {
        self.init(
            id: IntentID(command.id), payload: payload, key: key ?? IdempotencyKey(kind: Kind.id, command: command.id),
            source: .command(command.origin), dependencies: dependencies, trace: command.trace)
    }
}

/// One intent another waits for.
package struct IntentDependency: Sendable, Hashable {
    /// The intent waited for.
    package let target: IntentID
    /// How.
    package let kind: DependencyKind

    /// A dependency.
    package init(target: IntentID, kind: DependencyKind) {
        self.target = target
        self.kind = kind
    }
}

/// A dependency whose target still has to complete, with the target's state at creation.
private struct PendingDependency {
    /// The dependency.
    let dependency: IntentDependency
    /// The target's state.
    let targetState: IntentState
}

/// What an insertion did.
package enum IntentInsertion: Sendable, Equatable {
    /// A new row with this ID.
    case inserted(IntentID)
    /// A row with this intent ID already exists; nothing was written.
    case alreadyPresent(IntentID)
    /// A live row holds the idempotency key; nothing was written.
    case alreadyLive(IntentID)
}

/// Whether a new intent created at a remote step with frozen bytes is tracked until its first request starts.
package enum CreationTransmission: Sendable, Equatable {
    /// Not tracked: the intent counts as possibly sent from its creation, and a cancel answers `bytesFrozen`.
    case untracked
    /// Tracked from creation (`IntentTransmission` `clear`): until a request of its first step starts, a cancel removes
    /// it (a report the person takes back before it left this Mac).
    case trackedFromCreation
}
