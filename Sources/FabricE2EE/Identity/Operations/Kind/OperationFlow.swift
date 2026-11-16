internal import FabricCore
internal import FabricCrypto
internal import FabricProtocol
internal import FabricStore
internal import FabricWork
internal import os

/// Moving an operation between its phases (EI 1.28): forward through its program, back to a check, into
/// compensation, and to its end, each move mirrored into the journal row in the same transaction.
struct OperationFlow {
    /// The kind's context.
    let context: IdentityOperationContext

    /// The phase `payload` stands at.
    static func phase(of payload: IdentityOperationPayload) -> CurrentPhase {
        switch payload.position {
        case .main(let index):
            let program = OperationProgram.steps(for: payload.kind)
            return program.indices.contains(index) ? .main(program[index]) : .beyond
        case .compensation(let index):
            let steps = compensation(of: payload)
            return steps.indices.contains(index) ? .compensation(steps[index]) : .beyond
        }
    }

    /// The program index of the check with journal number `number` (the resume target of a patch phase).
    static func checkIndex(numbered number: Int64, in kind: IdentityOperationKind) -> Int? {
        OperationProgram.steps(for: kind).firstIndex { step in
            guard case .check = step.phase else {
                return false
            }
            return step.number == number
        }
    }

    /// The step after the current one: the next program phase or compensation step, recorded in the journal
    /// when the journal step changes, with the finished step's crash point due before the next request.
    func advance(_ payload: IdentityOperationPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        switch payload.position {
        case .main(let index):
            let program = OperationProgram.steps(for: payload.kind)
            guard program.indices.contains(index + 1) else {
                return .failed(.localFault)
            }
            var next = payload.entering(.main(index + 1))
            if program.indices.contains(index), program[index].number != program[index + 1].number {
                next.pendingCrash = .afterStep(program[index].number)
                try IdentityJournal.record(.running(try journalNumber(program[index + 1].number)), of: payload.operation, in: &txn)
            }
            return .next(.plan, next)
        case .compensation(let index):
            let steps = Self.compensation(of: payload)
            var next = payload.entering(.compensation(index + 1))
            if steps.indices.contains(index) {
                next.pendingCrash = .afterCompensation(steps[index].number)
            }
            guard steps.indices.contains(index + 1) else {
                return try end(next, payload.facts.pendingEnd ?? .concurrentReset, in: &txn)
            }
            try IdentityJournal.record(.compensating(steps[index + 1].number), of: payload.operation, in: &txn)
            return .next(.plan, next)
        }
    }

    /// Back to the program phase at `index` (a check a write resumes from, or step 8 after step 10 found a stale
    /// default).
    func jump(to index: Int, _ payload: IdentityOperationPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        let program = OperationProgram.steps(for: payload.kind)
        guard program.indices.contains(index) else {
            return .failed(.localFault)
        }
        try IdentityJournal.record(.running(try journalNumber(program[index].number)), of: payload.operation, in: &txn)
        return .next(.plan, payload.entering(.main(index)))
    }

    /// `enableBackup` whose version won its read-back found `current`, a later version another device created, in its
    /// place (EI 1.27): ours lost late. The operation goes back to step 5 with `current` as the winner, which deletes
    /// ours and adopts `current` with its key from secret storage, read until the other device stored it.
    func yieldLate(to current: ServerBackupVersion, _ payload: IdentityOperationPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        guard let index = Self.phaseIndex(.deleteBackup(.ourLosingVersion), in: payload.kind) else {
            return .failed(.localFault)
        }
        Log.backup.notice("a later backup version won after ours; ours is deleted")
        return try jump(to: index, payload.updatingFacts { $0.backup.winner = .theirs(current) }, in: &txn)
    }

    /// The program index of the first phase equal to `phase`.
    static func phaseIndex(_ phase: Phase, in kind: IdentityOperationKind) -> Int? {
        OperationProgram.steps(for: kind).firstIndex { $0.phase == phase }
    }

    /// Undoes the operation's secret-storage entries, then ends with `end` (EI 1.28 compensation); with nothing
    /// to undo it ends at once.
    func compensate(_ payload: IdentityOperationPayload, then end: IdentityOperationEnd, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        Log.identity.notice("identity operation compensates its secret-storage entries before ending")
        let pending = payload.updatingFacts { $0.pendingEnd = end }
        let steps = Self.compensation(of: pending)
        guard let first = steps.first else {
            return try self.end(pending, end, in: &txn)
        }
        try IdentityJournal.record(.compensating(first.number), of: payload.operation, in: &txn)
        return .next(.plan, pending.entering(.compensation(0)))
    }

    /// Ends the operation: the journal drops the material and records the end; an end that changed the own
    /// identity asks for the own device list again, so trust follows at once. Success settles the intent;
    /// `concurrentEditing` is DC 13.2's typed end; every other end is a precondition that did not hold.
    /// `consentRequired` carries a count, so it ends only through `askConsent`; reaching it here is a Fabric bug.
    func end(_ payload: IdentityOperationPayload, _ end: IdentityOperationEnd, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        guard end != .consentRequired else {
            return .failed(.localFault)
        }
        try IdentityJournal.end(payload.operation, end, keeping: try keptKey(payload, end, in: txn), in: &txn)
        return try settle(payload, end, in: &txn)
    }

    /// The key a successful operation keeps until the person confirms they saved it: the random recovery key it made
    /// and showed once (Set Up Recovery, Change Recovery Key to a new random key, Reset Identity). A passphrase key is
    /// not kept: the person typed what opens it.
    private func keptKey(_ payload: IdentityOperationPayload, _ end: IdentityOperationEnd, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> SecretStorageKey?
    {
        guard end == .succeeded else {
            return nil
        }
        switch payload.kind {
        case .setupRecovery(.random), .changeRecoveryKey(.newKey(.random)), .resetIdentity:
            switch try IdentityJournal.material(of: payload.operation, in: txn) {
            case .secretStorageKey(let key), .reset(_, let key): return key
            case .empty, .crossSigning, .backup: return nil
            }
        case .setupRecovery(.passphrase), .changeRecoveryKey(.newKey(.passphrase)), .changeRecoveryKey(.currentDefault), .bootstrapCrossSigning,
            .adoptIdentity, .adoptBackupKey, .enableBackup, .disableBackup, .resetBackup, .removeOtherCopies:
            return nil
        }
    }

    /// Ends `resetBackup` with `consentRequired`, keeping the server's key count the consent must name (EI 1.27, C73):
    /// nothing was created, written or deleted.
    func askConsent(_ payload: IdentityOperationPayload, keysAtRisk: Int64, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        try IdentityJournal.endAskingConsent(payload.operation, keysAtRisk: keysAtRisk, in: &txn)
        Log.backup.notice("backup reset needs consent: the server holds \(keysAtRisk, privacy: .public) keys of the version it would replace")
        return try settle(payload, .consentRequired, in: &txn)
    }

    /// What follows a journal end: the own device list asked for again after an identity change, and the intent's
    /// outcome.
    private func settle(_ payload: IdentityOperationPayload, _ end: IdentityOperationEnd, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        switch payload.kind {
        case .bootstrapCrossSigning, .resetIdentity, .adoptIdentity:
            let tracker = DeviceTracker(creator: context.creator)
            if try tracker.track([context.device.user], in: &txn) == 0 {
                try tracker.markDirty([context.device.user], in: &txn)
            }
        case .setupRecovery, .changeRecoveryKey, .adoptBackupKey, .enableBackup, .disableBackup, .resetBackup, .removeOtherCopies:
            break
        }
        switch end {
        case .succeeded:
            Log.identity.info("identity operation \(payload.kind.code.rawValue, privacy: .public) succeeded")
            return .succeeded
        case .concurrentEditing:
            Log.identity.notice("identity operation ended: another client kept overwriting the default key")
            return .failed(.concurrentEditing)
        case .concurrentReset, .resetSuperseded, .recoveryCreatedElsewhere, .concurrentRecoveryKeyChange, .crossSigningKeysNotHeld,
            .secretsDoNotMatchIdentity, .backupKeyUnavailable, .noIdentity, .backupVersionChanged, .deviceSignatureNotVisible, .consentRequired,
            .backupDisabled, .publicationUnconfirmed:
            Log.identity.notice("identity operation ended: \(cases: end)")
            return .failed(.preconditionFailed)
        }
    }

    /// The compensation steps of `payload`: the inverses of every patch a program phase planned (a write whose
    /// response was lost may have landed unconfirmed), newest first, each once, grouped as EI 1.28 orders them
    /// (the default back to O only while it is still N; our entries removed; our key description cleared). A
    /// reset that entered step 9 therefore always runs the compare-and-set from N back to the O it recorded,
    /// which is a no-op when the default is no longer N. Every inverse checks the latest copy, so undoing a
    /// patch that never landed changes nothing.
    static func compensation(of payload: IdentityOperationPayload) -> [CompensationStep] {
        var defaults: [SecretStoragePatch] = []
        var entries: [SecretStoragePatch] = []
        var descriptions: [SecretStoragePatch] = []
        for patch in payload.facts.planned.reversed() {
            switch (patch, patch.inverse) {
            case (.defaultKey(.unconditional(let to)), .none):
                if case .key(let previous) = payload.facts.seenDefault, previous != to {
                    defaults.append(.defaultKey(.compareAndSet(expected: .key(to), to: previous)))
                }
            case (.defaultKey, .some(let inverse)):
                defaults.append(inverse)
            case (.secret, .some(let inverse)):
                entries.append(inverse)
            case (.describeKey, .some(let inverse)):
                descriptions.append(inverse)
            case (.defaultKey, .none), (.secret, .none), (.describeKey, .none), (.clearKey, _), (.keyBackup, _):
                continue
            }
        }
        return [
            CompensationStep(number: 1, patches: distinct(defaults)), CompensationStep(number: 2, patches: distinct(entries)),
            CompensationStep(number: 3, patches: distinct(descriptions)),
        ].filter { !$0.patches.isEmpty }
    }

    /// `patches` without repeats, first occurrence kept: a phase planned again after going back to its check
    /// (fresh ciphertexts for the same secrets) has the same inverses, which run once.
    private static func distinct(_ patches: [SecretStoragePatch]) -> [SecretStoragePatch] {
        var seen: Set<SecretStoragePatch> = []
        return patches.filter { seen.insert($0).inserted }
    }

    /// A program step number as a journal step number.
    private func journalNumber(_ number: Int64) throws(StoreFailure) -> JournalStepNumber {
        do {
            return try JournalStepNumber(number)
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "identity operation step number out of range"))
        }
    }
}

/// Where an operation stands.
enum CurrentPhase: Sendable, Equatable {
    /// A program phase.
    case main(ProgramStep)
    /// A compensation step.
    case compensation(CompensationStep)
    /// Past the last phase: a Fabric bug.
    case beyond
}

/// One compensation step: its number (`compensating(k)`) and the inverse patches it applies.
struct CompensationStep: Sendable, Equatable {
    /// 1: the default back to O; 2: our entries removed; 3: our key description cleared.
    let number: Int64
    /// The inverse patches, newest first.
    let patches: [SecretStoragePatch]
}
