package import FabricCore
package import FabricStore
internal import FabricAPI
internal import FabricJSON
internal import os

/// `registry.sqlite`: every account's row and its lifecycle compare-and-set (EI 1.8, backbone 3.1).
///
/// Every transition is `UPDATE account SET stage = ?, stage_seq = stage_seq + 1 WHERE account_key = ? AND
/// stage_seq = ?`, checked against EI 1.8's table for this process's role inside the same transaction, and is
/// followed by `ProcessSignals.post(.accountsChanged)`. A process that loses the compare-and-set gets the row's
/// current state and re-decides. No transition deletes data; a row is removed only once its server logout is
/// done or, by the app, when its creation was interrupted.
///
/// ```swift
/// let registry = try await AccountRegistry.open(paths, writer: .agent, profile: .agent, signals: signals)
/// guard case .found(let row) = try await registry.account(key) else { return }
/// switch try await registry.transition(key, from: row.sequence, to: .retired(.copiedFromAnotherMac)) {
/// case .applied: stopOwning(key)
/// case .lostRace(let current): reconsider(current)
/// }
/// ```
package actor AccountRegistry {
    /// Which role this process writes as.
    package nonisolated let writer: RegistryWriter
    /// The database.
    private let database: SharedDatabase
    /// Where `accountsChanged` is posted.
    private let signals: any ProcessSignals
    #if DEBUG
        /// The test's observer of every committed write (`observeCommits(_:)`); none unless a test installs one.
        private var commitObserver: RegistryCommitObserver?
        /// The test's answers for the next reads (`failReads(_:)`), in order; none unless a test installs some.
        private var readFaults: [RegistryFailure?] = []
    #endif

    /// Opens (creating if missing) `registry.sqlite` under `paths` with this target's registry module; its connections
    /// count in `census` (`SharedDatabase.open`: standalone in every composition, CR-W13-112).
    package static func open(
        _ paths: FabricPaths, writer: RegistryWriter, profile: ConnectionProfile, signals: any ProcessSignals,
        census: ResourceCensus = .standalone()
    ) async throws(RegistryFailure) -> AccountRegistry {
        let modules: SchemaModuleSet
        do {
            modules = try SchemaModuleSet.registry
        } catch {
            throw .store(.constraint(ConstraintName(kind: .storeInvariant, detail: "registry module set: \(error)")))
        }
        return try await open(paths, writer: writer, profile: profile, signals: signals, modules: modules, census: census)
    }

    /// Opens `registry.sqlite` with `modules`, the registry module and the ones other subsystems keep in the
    /// same file (PN's `device_preference`); its connections count in `census`.
    package static func open(
        _ paths: FabricPaths, writer: RegistryWriter, profile: ConnectionProfile, signals: any ProcessSignals,
        modules: SchemaModuleSet, census: ResourceCensus = .standalone()
    ) async throws(RegistryFailure) -> AccountRegistry {
        do throws(StoreFailure) {
            let opening = try await SharedDatabase.open(paths.registry, kind: .registry, modules: modules, profile: profile, census: census)
            return AccountRegistry(database: opening.database, writer: writer, signals: signals)
        } catch {
            throw .store(error)
        }
    }

    /// A registry over an open database.
    package init(database: SharedDatabase, writer: RegistryWriter, signals: any ProcessSignals) {
        self.database = database
        self.writer = writer
        self.signals = signals
    }

    /// Closes this instance's connections to `registry.sqlite` (`SharedDatabase.close()`), as the end of the process
    /// that opened them does: a crash world's end action, so a simulated process gives its descriptors back (CR-W13-112).
    /// No composition root calls it. Every later read or write fails with `.store`; closing again does nothing more.
    package func close() async {
        await database.close()
    }

    #if DEBUG
        /// Calls `observer` after every write transaction of this registry commits, with every row as that transaction
        /// left them (EI 1.8's invariants, checked at each commit instead of by sampling reads, run-17 CR-LIFECYCLE). Debug
        /// builds only: a crash matrix judges every registry state a process ever committed, which a later read cannot
        /// see once the next commit replaced it. A write that a crash point stops after its `COMMIT` is not reported; the
        /// state it left is what the successor reads.
        package func observeCommits(_ observer: @escaping @Sendable (RegistryCommit) -> Void) {
            commitObserver = RegistryCommitObserver(observe: observer)
        }

        /// Answers the next reads of this registry (`accounts()`, `account(_:)`) with `faults` in order: a failure fails
        /// that read without touching the database, nil lets it through. Debug builds only: a test fails exactly the read
        /// it means (the second of two, a read during a retry's backoff), as a busy or damaged registry would.
        package func failReads(_ faults: [RegistryFailure?]) {
            readFaults = faults
        }

        /// The installed answer of this read, if a test installed one.
        private func readFault() -> RegistryFailure? {
            readFaults.isEmpty ? nil : readFaults.removeFirst()
        }
    #endif

    /// Runs `body` in one write transaction of the database; in debug builds with an observer installed, the transaction
    /// also reads every row before its `COMMIT`, and the observer hears them once the commit returned.
    private func committing<Value: Sendable>(
        _ body: @escaping @Sendable (inout DatabaseTransaction) throws(StoreFailure) -> Value
    ) async throws(StoreFailure) -> Value {
        #if DEBUG
            if let observer = commitObserver {
                let observed = try await database.write { txn throws(StoreFailure) in
                    let value = try body(&txn)
                    return ObservedCommit(value: value, rows: try txn.query(RegistryAllQuery.all, NoBindings()).map(\.account))
                }
                observer.observe(RegistryCommit(rows: observed.rows))
                return observed.value
            }
        #endif
        return try await database.write(body)
    }

    /// Every account in display order.
    package func accounts() async throws(RegistryFailure) -> [RegisteredAccount] {
        #if DEBUG
            if let fault = readFault() {
                throw fault
            }
        #endif
        do throws(StoreFailure) {
            return try await database.read { txn throws(StoreFailure) in
                try txn.query(RegistryAllQuery.all, NoBindings()).map(\.account)
            }
        } catch {
            throw .store(error)
        }
    }

    /// One account's row.
    package func account(_ key: AccountKey) async throws(RegistryFailure) -> RegistryLookup {
        #if DEBUG
            if let fault = readFault() {
                throw fault
            }
        #endif
        do throws(StoreFailure) {
            return try await database.read { txn throws(StoreFailure) in
                try Self.row(key, in: txn).map(RegistryLookup.found) ?? .confirmedAbsent
            }
        } catch {
            throw .store(error)
        }
    }

    /// Registers a new device's account at `creating(creatingKey)` (app only; EI 1.9).
    package func create(_ registration: NewRegistration) async throws(RegistryFailure) -> RegisteredAccount {
        guard case .app = writer else {
            throw .creationForbidden(writer)
        }
        let stored = StoredStage(.creating(.creatingKey), access: registration.access)
        let replaces: String? =
            switch registration.replaces {
            case .original: nil
            case .replacing(let guest): guest.rawValue
            }
        let attempt: CreationAttempt
        do throws(StoreFailure) {
            attempt = try await committing { txn throws(StoreFailure) in
                guard try Self.row(registration.key, in: txn) == nil else {
                    return .exists
                }
                try txn.execute(
                    RegistryInsertStatement.insert,
                    Parameters(
                        registration.key.rawValue, registration.userId.rawValue, registration.deviceId.rawValue,
                        registration.homeserver.baseText, stored.code, stored.detail, registration.access.code, replaces, registration.signIn.code))
                guard let created = try Self.row(registration.key, in: txn) else {
                    throw .constraint(ConstraintName(kind: .storeInvariant, detail: "inserted registry row missing"))
                }
                return .created(created)
            }
        } catch {
            throw .store(error)
        }
        switch attempt {
        case .exists:
            throw .alreadyRegistered(registration.key)
        case .created(let created):
            signals.post(.accountsChanged)
            return created
        }
    }

    /// Moves `key` from the stage it held at `expected` to `stage`, if EI 1.8 lets this writer make the change.
    package func transition(
        _ key: AccountKey, from expected: StageSequence, to stage: AccountStage
    ) async throws(RegistryFailure) -> TransitionOutcome {
        try await transition(key, from: expected, to: stage, leaves: [])
    }

    /// Moves `key` from the stage it held at `expected` to `stage` after the account signed in again on its row (a soft
    /// logout's re-authentication, EI 1.11), writing how it signed in this time in the same compare-and-set: a password
    /// sign-in over a row that once signed in with single sign-on, or the other way round, makes Change Password ask for
    /// the field the account has now (DESIGN 3.24.2).
    package func transition(
        _ key: AccountKey, from expected: StageSequence, to stage: AccountStage, signedInBy method: SignInMethod
    ) async throws(RegistryFailure) -> TransitionOutcome {
        try await transition(key, from: expected, to: stage, leaves: [], signIn: method)
    }

    /// Records how `key` signed in when its row does not say (`notRecorded`: a row written before Fabric recorded the
    /// method), from a fact learnt later, such as a server that offers only one way to sign in (DESIGN 3.24.2). A row
    /// that records a method keeps it: only a sign-in on the row changes a recorded method. No stage changes, so the
    /// sequence stays; `accountsChanged` is posted when the row changed. Returns whether it did.
    @discardableResult
    package func recordSignIn(_ key: AccountKey, _ method: SignInMethod) async throws(RegistryFailure) -> Bool {
        guard method != .notRecorded else {
            return false
        }
        let recorded: Bool
        do throws(StoreFailure) {
            recorded = try await committing { txn throws(StoreFailure) -> Bool in
                try txn.execute(RegistrySignInStatement.recordUnrecorded, Parameters(method.code, key.rawValue))
                return try txn.changes() == 1
            }
        } catch {
            throw .store(error)
        }
        if recorded {
            signals.post(.accountsChanged)
        }
        return recorded
    }

    /// Enters a guest's logout journal (`loggingOut(.stoppingOwners)`, app only) with one `pending_guest_leave` row per
    /// room in `leaves`, in the same compare-and-set (EI 1.11): the leaves its `serverLogout` step sends after the wipe.
    package func beginGuestLogout(
        _ key: AccountKey, from expected: StageSequence, leaves: [RoomId]
    ) async throws(RegistryFailure) -> TransitionOutcome {
        try await transition(key, from: expected, to: .loggingOut(.stoppingOwners), leaves: leaves)
    }

    /// The compare-and-set of a stage change, writing `leaves` as `pending_guest_leave` rows and, for a sign-in on the row,
    /// its method `signIn` in the same transaction.
    private func transition(
        _ key: AccountKey, from expected: StageSequence, to stage: AccountStage, leaves: [RoomId], signIn: SignInMethod? = nil
    ) async throws(RegistryFailure) -> TransitionOutcome {
        let writer = writer
        let rooms = leaves.map(\.rawValue)
        let attempt: TransitionAttempt
        do throws(StoreFailure) {
            attempt = try await committing { txn throws(StoreFailure) in
                guard let current = try Self.row(key, in: txn) else {
                    return .notFound
                }
                guard current.sequence == expected else {
                    return .lostRace(current)
                }
                let change = StageChange(from: current.stage, to: stage, writer: writer)
                switch StageTransition.judge(change) {
                case .forbiddenForWriter: return .forbidden(change)
                case .invalid: return .invalid(change)
                case .permitted: break
                }
                let stored = StoredStage(stage, access: current.access)
                if let signIn {
                    try txn.execute(
                        RegistrySignedInTransitionStatement.transition, Parameters(stored.code, stored.detail, signIn.code, key.rawValue, expected.value))
                } else {
                    try txn.execute(
                        RegistryTransitionStatement.transition, Parameters(stored.code, stored.detail, key.rawValue, expected.value))
                }
                guard try txn.changes() == 1, let updated = try Self.row(key, in: txn) else {
                    throw .constraint(ConstraintName(kind: .storeInvariant, detail: "registry transition changed no row"))
                }
                for room in rooms {
                    try txn.execute(PendingGuestLeaveInsert.insert, Parameters(key.rawValue, room))
                }
                return .applied(updated)
            }
        } catch {
            throw .store(error)
        }
        return try settle(attempt, key: key)
    }

    /// Makes the guest `key` a full account (EI 1.36 step 5, app only): access `guest → member` at `expected`, moving
    /// `softLoggedOut(.upgradeInterrupted)` to `active` in the same compare-and-set, then `accountsChanged`. Only a guest row
    /// that is `active` or `softLoggedOut` changes; the access never moves `member → guest`.
    package func transitionAccess(
        _ key: AccountKey, from expected: StageSequence, to access: AccountAccess
    ) async throws(RegistryFailure) -> TransitionOutcome {
        guard case .app = writer else {
            throw .appOnlyChange(writer)
        }
        guard case .member = access else {
            throw .accessUnchanged(access)
        }
        let attempt: TransitionAttempt
        do throws(StoreFailure) {
            attempt = try await committing { txn throws(StoreFailure) in
                guard let current = try Self.row(key, in: txn) else {
                    return .notFound
                }
                guard current.sequence == expected else {
                    return .lostRace(current)
                }
                let stage: AccountStage
                switch (current.access, current.stage) {
                case (.guest, .softLoggedOut(.upgradeInterrupted)): stage = .active
                case (.guest, .active), (.guest, .softLoggedOut): stage = current.stage
                case (.guest, _), (.member, _), (.unknown, _):
                    return .invalid(StageChange(from: current.stage, to: current.stage, writer: .app))
                }
                let stored = StoredStage(stage, access: .member)
                try txn.execute(
                    RegistryAccessStatement.transition,
                    Parameters(AccountAccess.member.code, stored.code, stored.detail, SignInMethod.password.code, key.rawValue, expected.value))
                guard try txn.changes() == 1, let updated = try Self.row(key, in: txn) else {
                    throw .constraint(ConstraintName(kind: .storeInvariant, detail: "registry access transition changed no row"))
                }
                return .applied(updated)
            }
        } catch {
            throw .store(error)
        }
        return try settle(attempt, key: key)
    }

    /// Finishes the creation of `row`, which replaces a guest and whose creation transaction committed (EI 1.8, app only):
    /// one compare-and-set over both rows, `row` `creating(creatingStore) → active` at its sequence and the guest it names
    /// `active` or `softLoggedOut` `→ retired(.replacedAtUpgrade)` only while that guest's access is still `guest`; a guest
    /// that is not ownable or became a member meanwhile keeps its stage, and only `row` changes. Then `accountsChanged`, so
    /// no reader sees the two ownable together.
    package func finishReplacement(_ row: RegisteredAccount) async throws(RegistryFailure) -> ReplacementOutcome {
        guard case .app = writer else {
            throw .appOnlyChange(writer)
        }
        guard case .replacing(let guest) = row.replaces else {
            throw .invalidTransition(StageChange(from: row.stage, to: .active, writer: .app))
        }
        let active = StoredStage(.active, access: row.access)
        let retired = StoredStage(.retired(.replacedAtUpgrade), access: .guest)
        let attempt: ReplacementAttempt
        do throws(StoreFailure) {
            attempt = try await committing { txn throws(StoreFailure) in
                guard let current = try Self.row(row.key, in: txn) else {
                    return .notFound
                }
                guard current.sequence == row.sequence, current.stage == .creating(.creatingStore) else {
                    return .lostRace(current)
                }
                try txn.execute(
                    RegistryTransitionStatement.transition, Parameters(active.code, active.detail, row.key.rawValue, row.sequence.value))
                guard try txn.changes() == 1, let finished = try Self.row(row.key, in: txn) else {
                    throw .constraint(ConstraintName(kind: .storeInvariant, detail: "registry replacement changed no row"))
                }
                try txn.execute(RegistryReplacedGuestStatement.retire, Parameters(retired.code, retired.detail, guest.rawValue))
                let guestRetired = try txn.changes() == 1
                return .applied(finished, guestRetired ? .retired : .leftAsItWas)
            }
        } catch {
            throw .store(error)
        }
        switch attempt {
        case .applied(let finished, let guestOutcome):
            Log.identity.notice("registry replacement applied; the replaced guest \(guestOutcome.name, privacy: .public)")
            signals.post(.accountsChanged)
            return .applied(finished, guest: guestOutcome)
        case .lostRace(let current):
            return .lostRace(current: current)
        case .notFound:
            throw .accountNotFound(row.key)
        }
    }

    /// The leaves a removed guest still owes (`pending_guest_leave`, EI 1.11), in room order.
    package func pendingGuestLeaves(_ key: AccountKey) async throws(RegistryFailure) -> [RoomId] {
        do throws(StoreFailure) {
            return try await database.read { txn throws(StoreFailure) in
                try txn.query(PendingGuestLeaveQuery.of, key.rawValue).map { text throws(StoreFailure) in
                    guard let room = try? RoomId(text) else {
                        throw .corruptRow(RowLocation(module: .accountRegistry, column: "pending_guest_leave.room_id", defect: .outOfRange))
                    }
                    return room
                }
            }
        } catch {
            throw .store(error)
        }
    }

    /// Adds leaves a guest's journal owes for rooms its stopped store holds that the rows lack (EI 1.11
    /// `savingServerLogout`); a room already listed changes nothing.
    package func addPendingGuestLeaves(_ key: AccountKey, rooms: [RoomId]) async throws(RegistryFailure) {
        let texts = rooms.map(\.rawValue)
        do throws(StoreFailure) {
            try await committing { txn throws(StoreFailure) in
                for room in texts {
                    try txn.execute(PendingGuestLeaveInsert.insert, Parameters(key.rawValue, room))
                }
            }
        } catch {
            throw .store(error)
        }
    }

    /// Deletes one leave a guest owed, once the server answered it (2xx, 403 or 404, EI 1.11).
    package func removePendingGuestLeave(_ key: AccountKey, room: RoomId) async throws(RegistryFailure) {
        let text = room.rawValue
        do throws(StoreFailure) {
            try await committing { txn throws(StoreFailure) in
                try txn.execute(PendingGuestLeaveDelete.one, Parameters(key.rawValue, text))
            }
        } catch {
            throw .store(error)
        }
    }

    /// Every stored account lock, by account (CR-W12-72): what the app's restriction board starts from at launch. A row
    /// whose key does not parse is left out and logged, since a lock is never worth refusing the launch for.
    package func locks() async throws(RegistryFailure) -> [AccountKey: AccountLock] {
        let rows: [AccountLockRow]
        do throws(StoreFailure) {
            rows = try await database.read { txn throws(StoreFailure) in
                try txn.query(AccountLockQuery.all, NoBindings())
            }
        } catch {
            throw .store(error)
        }
        var locks: [AccountKey: AccountLock] = [:]
        for row in rows {
            guard let key = try? AccountKey(row.key) else {
                Log.identity.error("a stored account lock names no valid account key")
                continue
            }
            locks[key] = AccountLock(reason: row.reason.map(UserText.init))
        }
        return locks
    }

    /// The stored lock of `key` (CR-W12-72): what the account's restriction watch starts from when its process begins
    /// to own it, so the first request the server answers proves the lock lifted.
    package func lock(of key: AccountKey) async throws(RegistryFailure) -> StoredLock {
        do throws(StoreFailure) {
            let row = try await database.read { txn throws(StoreFailure) in
                try txn.query(AccountLockByKeyQuery.byKey, key.rawValue).first
            }
            return row.map { StoredLock.locked(AccountLock(reason: $0.reason.map(UserText.init))) } ?? .unlocked
        } catch {
            throw .store(error)
        }
    }

    /// Stores that the server locked `key`, with its reason (either writer; CR-W12-72), and posts `accountsChanged` so
    /// another process's session state reads it. An account the registry no longer lists stores nothing.
    package func storeLock(_ lock: AccountLock, for key: AccountKey) async throws(RegistryFailure) {
        let reason = lock.reason.flatMap(Self.storedText)
        do throws(StoreFailure) {
            try await committing { txn throws(StoreFailure) in
                try txn.execute(AccountLockStatement.store, Parameters(key.rawValue, reason, key.rawValue))
            }
        } catch {
            throw .store(error)
        }
        signals.post(.accountsChanged)
    }

    /// Removes the stored lock of `key`, if any (either writer; CR-W12-72): the lock was proven lifted, or the server
    /// suspends the account instead. Posts `accountsChanged` only when a lock was removed.
    package func clearLock(of key: AccountKey) async throws(RegistryFailure) {
        let removed: Bool
        do throws(StoreFailure) {
            removed = try await committing { txn throws(StoreFailure) -> Bool in
                guard try txn.query(AccountLockByKeyQuery.byKey, key.rawValue).first != nil else {
                    return false
                }
                try txn.execute(AccountLockClear.one, key.rawValue)
                return true
            }
        } catch {
            throw .store(error)
        }
        if removed {
            signals.post(.accountsChanged)
        }
    }

    /// The text a reason is stored as: its JSON string, as every other server text Fabric keeps is written.
    private static func storedText(_ reason: UserText) -> String? {
        guard case .string(let text) = reason.jsonValue() else {
            return nil
        }
        return text
    }

    /// Reports what a transition's transaction decided.
    private func settle(_ attempt: TransitionAttempt, key: AccountKey) throws(RegistryFailure) -> TransitionOutcome {
        switch attempt {
        case .applied(let updated):
            let stored = StoredStage(updated.stage, access: updated.access)
            Log.identity.notice("registry transition applied: stage code \(stored.code, privacy: .public)")
            signals.post(.accountsChanged)
            return .applied(updated)
        case .lostRace(let current):
            return .lostRace(current: current)
        case .notFound:
            throw .accountNotFound(key)
        case .forbidden(let change):
            Log.identity.error("registry transition refused for this writer")
            throw .forbidden(change)
        case .invalid(let change):
            throw .invalidTransition(change)
        }
    }

    /// Removes `key`'s row at `expected`, with its owed guest leaves and its stored lock: either after its server
    /// logout (`loggingOut(.serverLogout)`, either role, EI 1.11) or, by the app, after an interrupted creation
    /// (`creating`, EI 1.7). Nothing else is removed: every other stage keeps its row.
    package func remove(_ key: AccountKey, expected: StageSequence) async throws(RegistryFailure) -> RemovalOutcome {
        let writer = writer
        let attempt: TransitionAttempt
        do throws(StoreFailure) {
            attempt = try await committing { txn throws(StoreFailure) in
                guard let current = try Self.row(key, in: txn) else {
                    return .notFound
                }
                guard current.sequence == expected else {
                    return .lostRace(current)
                }
                switch (current.stage, writer) {
                case (.loggingOut(.serverLogout), _), (.creating, .app): break
                case (.creating, .agent), (.active, _), (.softLoggedOut, _), (.retired, _), (.loggingOut, _), (.unknown, _):
                    return .forbidden(StageChange(from: current.stage, to: current.stage, writer: writer))
                }
                try txn.execute(RegistryRemoveStatement.remove, Parameters(key.rawValue, expected.value))
                try txn.execute(PendingGuestLeaveClear.all, key.rawValue)
                try txn.execute(AccountLockClear.one, key.rawValue)
                return .applied(current)
            }
        } catch {
            throw .store(error)
        }
        switch attempt {
        case .applied:
            signals.post(.accountsChanged)
            return .removed
        case .lostRace(let current):
            return .lostRace(current: current)
        case .notFound:
            throw .accountNotFound(key)
        case .forbidden(let change), .invalid(let change):
            throw .removalForbidden(change)
        }
    }

    /// The row of `key` in `txn`, if any (an internal lookup of a successful query).
    private static func row(_ key: AccountKey, in txn: borrowing DatabaseTransaction) throws(StoreFailure)
        -> RegisteredAccount?
    {
        try txn.query(RegistryRowQuery.byKey, key.rawValue).first?.account
    }
}

/// What the creating transaction found.
private enum CreationAttempt: Sendable {
    /// The key was registered already.
    case exists
    /// The new row.
    case created(RegisteredAccount)
}

/// What the joint compare-and-set's transaction decided.
private enum ReplacementAttempt: Sendable {
    /// Written; the finished row and what became of the guest.
    case applied(RegisteredAccount, ReplacedGuestOutcome)
    /// The row moved; its current state.
    case lostRace(RegisteredAccount)
    /// No row.
    case notFound
}

/// What a transition's transaction decided.
private enum TransitionAttempt: Sendable {
    /// Written; the row afterwards (or, for a removal, before).
    case applied(RegisteredAccount)
    /// The sequence moved; the current row.
    case lostRace(RegisteredAccount)
    /// No row.
    case notFound
    /// This writer may not make the change.
    case forbidden(StageChange)
    /// No writer may make the change.
    case invalid(StageChange)
}

#if DEBUG
    /// The registry as one committed write left it, for a test's `AccountRegistry.observeCommits(_:)` (debug builds only).
    package struct RegistryCommit: Sendable {
        /// Every row after the commit, in display order.
        package let rows: [RegisteredAccount]
    }

    /// A test's observer of the registry's commits.
    private struct RegistryCommitObserver: Sendable {
        /// Called after each commit.
        let observe: @Sendable (RegistryCommit) -> Void
    }

    /// What an observed write transaction returned, with the rows it read before its `COMMIT`.
    private struct ObservedCommit<Value: Sendable>: Sendable {
        /// The body's value.
        let value: Value
        /// Every row before the `COMMIT`.
        let rows: [RegisteredAccount]
    }
#endif
