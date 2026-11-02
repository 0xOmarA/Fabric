package import FabricAccount
internal import FabricCore
package import FabricE2EE
package import FabricStore
internal import FabricWork
internal import os

/// Where key backup stands for EI 1.12's `backupDecided` item, read from `backup_state` and the held backup key.
///
/// The preference is `m.key_backup` as the account-data step applied it (or as the user's own toggle confirmed it): a
/// disabled preference is the user's decision, wherever it was made (S8). Otherwise backup is on once the server's
/// version is known and its trust lets this device upload to it. A preference that says enabled, with a held key that
/// opens the known version while the stored trust does not yet allow uploads (the key arrived after the version was
/// read: secret sharing after verification), is backup this device can turn on by itself.
enum BackupDecision: Sendable, Equatable {
    /// The user turned backup off (`m.key_backup.enabled` is false).
    case declined
    /// A known version whose trust allows uploads, and backup is not turned off.
    case enabled
    /// `m.key_backup.enabled` is true and the held key opens the known version, whose stored trust does not reflect it yet.
    case keyObtainable(KnownBackupVersion)
    /// Nothing decides yet: no version read, no trusted version, or no key; the user acts (enter the recovery key, turn
    /// backup on, verify this device).
    case undecided

    /// The decision in `source` (the owner's transaction or a reader snapshot).
    static func reading<Source: TrustSource & ~Copyable>(in source: borrowing Source) throws(StoreFailure) -> BackupDecision {
        let state = try BackupStateStore.current(in: source)
        if case .disabled = state.preference {
            return .declined
        }
        guard let version = state.known else {
            return .undecided
        }
        if state.trust.allowsUpload {
            return .enabled
        }
        guard case .enabled = state.preference, try BackupKeys.openingKey(for: version, in: source) != nil else {
            return .undecided
        }
        return .keyObtainable(version)
    }
}

/// The `backupDecided` item (EI 1.12, 1.27): done once backup is trusted and enabled, or the user turned it off (on this
/// device or another, through `m.key_backup`). With `m.key_backup.enabled` true and the key at hand it turns backup on
/// without asking: the version's trust is evaluated again with the held key, after which the restore and upload jobs run
/// by themselves (they need no intent); otherwise it waits for the user. Member owners only: a guest has no backup.
package struct BackupDecidedDriver: BootstrapItemDriver {
    /// This device.
    private let own: OwnDevice

    /// The driver of `own`'s account.
    package init(own: OwnDevice) {
        self.own = own
    }

    /// `backupDecided`.
    package var item: BootstrapItem { .backupDecided }

    /// Met when backup is on or turned off.
    package func condition(in txn: borrowing WriteTransaction) throws(StoreFailure) -> BootstrapCondition {
        switch try BackupDecision.reading(in: txn) {
        case .enabled, .declined: .met
        case .keyObtainable, .undecided: .unmet
        }
    }

    /// Turns backup on when the preference asks for it and the key is held; the item is met at its next evaluation. In
    /// every case nothing runs as an intent of the item, so it waits (`awaitingUser`).
    package func start(in txn: inout WriteTransaction) throws(StoreFailure) -> BootstrapStart {
        guard case .keyObtainable(let version) = try BackupDecision.reading(in: txn) else {
            return .awaitingUser
        }
        let trust = try BackupTrustEvaluation.evaluate(version, own: own, in: txn)
        try BackupStateStore.setTrust(trust.code, in: &txn)
        Log.backup.info("m.key_backup asks for backup and the key is held: trust \(String(describing: trust.code), privacy: .public)")
        return .awaitingUser
    }
}

/// Evaluates `backupDecided` again after each commit that changes the backup state or trust (EI 1.12): the acquisition's
/// evaluation runs before the version read it asks for has answered, so the item is decided only when that read, an
/// `m.key_backup` change, a held key or the user's own operation lands. It reads first and writes only when the pending
/// item can move (backup on, turned off, or turnable on by itself); a settled item is never touched again. Both roles run
/// it in member owners.
package struct BackupDecisionLoop: SupervisedLoop {
    /// `backupDecision`.
    package static let name = LoopName("backupDecision")

    /// The commits that may move the item.
    private static let interest: Set<InputKind> = [.keyBackup, .trust]

    /// The lease's writer.
    private let writer: FencedWriter
    /// The lease's readers.
    private let readers: ReaderPool
    /// The writer's change feed.
    private let feed: ChangeFeed
    /// This device.
    private let own: OwnDevice
    /// The commit context of each evaluation.
    private let context: @Sendable () -> CommitContext

    /// A loop over the lease's writer, readers and feed for `own`'s account.
    package init(
        writer: FencedWriter, readers: ReaderPool, feed: ChangeFeed, own: OwnDevice, context: @escaping @Sendable () -> CommitContext
    ) {
        self.writer = writer
        self.readers = readers
        self.feed = feed
        self.own = own
        self.context = context
    }

    /// Looks once (a commit may have landed since the acquisition's evaluation), then after each relevant commit.
    package func run(liveness: LivenessReporter) async throws(LoopExit) {
        let subscription = feed.subscribe(Self.interest)
        try await step()
        liveness.progressed()
        for await _ in subscription.wakeups {
            _ = subscription.drain()
            try await step()
            liveness.progressed()
        }
    }

    /// Reads the item and the decision, and evaluates the item when it can move.
    private func step() async throws(LoopExit) {
        let movable: Bool
        do {
            movable = try await readers.read { snapshot throws(StoreFailure) in
                guard let row = try DeviceBootstrap.rows(in: snapshot).first(where: { $0.item == .backupDecided }), row.state == .pending else {
                    return false
                }
                return Self.moves(try BackupDecision.reading(in: snapshot))
            }.value
        } catch {
            throw LoopExit(error)
        }
        guard movable else {
            return
        }
        let drivers = BootstrapDrivers([BackupDecidedDriver(own: own)])
        do {
            _ = try await writer.write(.job(Self.job, TraceID.random()), context: context()) { txn throws(StoreFailure) in
                _ = try DeviceBootstrap.evaluate(with: drivers, in: &txn)
            }
        } catch {
            throw LoopExit(error)
        }
    }

    /// Whether a pending item with `decision` has something to record.
    static func moves(_ decision: BackupDecision) -> Bool {
        switch decision {
        case .enabled, .declined, .keyObtainable: true
        case .undecided: false
        }
    }

    /// The origin of the evaluations.
    private static let job = JobName("runtime.backupDecision")
}
