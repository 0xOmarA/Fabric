package import FabricCore
package import FabricStore
internal import FabricAPI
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

    /// Opens (creating if missing) `registry.sqlite` under `paths` with this target's registry module.
    package static func open(
        _ paths: FabricPaths, writer: RegistryWriter, profile: ConnectionProfile, signals: any ProcessSignals
    ) async throws(RegistryFailure) -> AccountRegistry {
        let modules: SchemaModuleSet
        do {
            modules = try SchemaModuleSet.registry
        } catch {
            throw .store(.constraint(ConstraintName(kind: .storeInvariant, detail: "registry module set: \(error)")))
        }
        return try await open(paths, writer: writer, profile: profile, signals: signals, modules: modules)
    }

    /// Opens `registry.sqlite` with `modules`, the registry module and the ones other subsystems keep in the
    /// same file (PN's `device_preference`).
    package static func open(
        _ paths: FabricPaths, writer: RegistryWriter, profile: ConnectionProfile, signals: any ProcessSignals,
        modules: SchemaModuleSet
    ) async throws(RegistryFailure) -> AccountRegistry {
        do throws(StoreFailure) {
            let opening = try await SharedDatabase.open(paths.registry, kind: .registry, modules: modules, profile: profile)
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

    /// Every account in display order.
    package func accounts() async throws(RegistryFailure) -> [RegisteredAccount] {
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
        let stored = StoredStage(.creating(.creatingKey))
        let attempt: CreationAttempt
        do throws(StoreFailure) {
            attempt = try await database.write { txn throws(StoreFailure) in
                guard try Self.row(registration.key, in: txn) == nil else {
                    return .exists
                }
                try txn.execute(
                    RegistryInsertStatement.insert,
                    Parameters(
                        registration.key.rawValue, registration.userId.rawValue, registration.deviceId.rawValue,
                        registration.homeserver.baseText, stored.code, stored.detail))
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
        let writer = writer
        let stored = StoredStage(stage)
        let attempt: TransitionAttempt
        do throws(StoreFailure) {
            attempt = try await database.write { txn throws(StoreFailure) in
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
                try txn.execute(
                    RegistryTransitionStatement.transition, Parameters(stored.code, stored.detail, key.rawValue, expected.value))
                guard try txn.changes() == 1, let updated = try Self.row(key, in: txn) else {
                    throw .constraint(ConstraintName(kind: .storeInvariant, detail: "registry transition changed no row"))
                }
                return .applied(updated)
            }
        } catch {
            throw .store(error)
        }
        switch attempt {
        case .applied(let updated):
            Log.identity.notice("registry transition applied: stage code \(stored.code, privacy: .public)")
            signals.post(.accountsChanged)
            return .applied(updated)
        case .lostRace(let current):
            return .lostRace(current: current)
        case .notFound:
            throw .accountNotFound(key)
        case .forbidden(let change):
            Log.identity.error("registry transition refused for this writer: stage code \(stored.code, privacy: .public)")
            throw .forbidden(change)
        case .invalid(let change):
            throw .invalidTransition(change)
        }
    }

    /// Removes `key`'s row at `expected`: either after its server logout (`loggingOut(.serverLogout)`, either
    /// role, EI 1.11) or, by the app, after an interrupted creation (`creating`, EI 1.7). Nothing else is
    /// removed: every other stage keeps its row.
    package func remove(_ key: AccountKey, expected: StageSequence) async throws(RegistryFailure) -> RemovalOutcome {
        let writer = writer
        let attempt: TransitionAttempt
        do throws(StoreFailure) {
            attempt = try await database.write { txn throws(StoreFailure) in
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
