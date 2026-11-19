package import FabricAPI
package import FabricAccount
package import FabricCore
package import FabricE2EE
internal import FabricJSON
internal import FabricProtocol
package import FabricStore
package import FabricSync
package import FabricWork
internal import Synchronization
internal import os

/// The conformance FabricRuntime gives `RollbackMarkerEditing` (EI 5.2 D8): DC's `SharedDocumentEditor` for the
/// requests and `SharedDocumentMerge` over `RollbackMarkerPatch.advanceMarker` for the rule (DC 13.3), on this
/// device's entry in `app.fabric.rollback_markers` (`RollbackMarkerDocument`); the precondition lives in the merge,
/// so a resend after a lost response re-reads and re-checks it. Each fetch also reads the server's device list and
/// leaves out the entries of devices it no longer names, so the next write drops them; when the list cannot be read
/// nothing is left out.
package struct SharedDocumentMarkerEditor: RollbackMarkerEditing {
    /// The device whose marker this is.
    private let device: DeviceId
    /// DC's editor of the account's documents.
    private let editor: SharedDocumentEditor
    /// The document every device's marker shares.
    private let key: SharedDocumentKey

    /// The editor of `device`'s marker.
    package init(device: DeviceId, editor: SharedDocumentEditor) throws(IdentifierError) {
        self.device = device
        self.editor = editor
        key = .globalAccountData(try EventType(RollbackMarkerDocument.type))
    }

    /// `GET` the document, then the account's devices; 404 is `.absent`. The entries of devices the server no longer
    /// lists are left out; this device's entry is always kept.
    package func fetchLatest(trace: TraceID) async throws(RemoteFailure) -> MarkerCopy {
        guard case .present(let content) = try await editor.fetchLatest(key, trace: trace) else {
            return .absent
        }
        guard let live = await editor.accountDevices(trace: trace) else {
            return .present(content)
        }
        return .present(RollbackMarkerDocument.keeping(live.union([device.rawValue]), in: content))
    }

    /// DC 13.3's merge of `advanceMarker`.
    package func merge(_ advance: MarkerAdvance, onto latest: MarkerCopy) -> MarkerMerge {
        guard let edit = edit(for: advance) else {
            return .preconditionFailed
        }
        switch SharedDocumentMerge.merge(edit, onto: Self.document(latest), policy: .waitForUser) {
        case .write(.content(let content)): return .write(MarkerWrite(content: content))
        case .alreadyApplied: return .alreadyApplied
        case .write(.pushRule), .write(.tag), .needsAttention, .preconditionFailed: return .preconditionFailed
        }
    }

    /// `PUT` the frozen content once.
    package func put(_ write: MarkerWrite, trace: TraceID) async throws(RemoteFailure) {
        try await editor.put(.content(write.content), to: key, trace: trace)
    }

    /// DC 13.2's read-back check.
    package func isApplied(_ advance: MarkerAdvance, in latest: MarkerCopy) -> Bool {
        guard let edit = edit(for: advance) else {
            return false
        }
        return SharedDocumentMerge.isEffectPresent(edit, in: Self.document(latest))
    }

    /// The typed patch for `advance`: `.rollbackMarker(device, .advanceMarker(store, watermark))`.
    private func edit(for advance: MarkerAdvance) -> KeyedDocumentEdit? {
        guard let store = try? MarkerStoreID(advance.store.text), let watermark = try? MarkerWatermark(advance.watermark) else {
            return nil
        }
        return try? KeyedDocumentEdit(.rollbackMarker(device, .advanceMarker(store, watermark)))
    }

    /// The copy in DC's form.
    private static func document(_ copy: MarkerCopy) -> LatestDocument {
        switch copy {
        case .absent: .absent
        case .present(let content): .present(content)
        }
    }
}

/// The conformance FabricRuntime gives `GateRetirementSink` (W7.4 request): FabricAccount's `AccountRetirement`,
/// mapping `serverAhead` to `.rolledBack(.serverAhead)` and `storeIdentityConflict` to `.storeIdentityConflict`.
package struct RegistryRetirements: GateRetirementSink {
    /// The registry.
    private let registry: AccountRegistry
    /// The account.
    private let account: AccountKey

    /// The sink of `account` in `registry`.
    package init(registry: AccountRegistry, account: AccountKey) {
        self.registry = registry
        self.account = account
    }

    /// Retires the account; an account already retired counts as recorded.
    package func record(_ reason: MarkerRetirement) async -> RetirementRecording {
        let mapped: RetirementReason =
            switch reason {
            case .serverAhead: .rolledBack(.serverAhead)
            case .storeIdentityConflict: .storeIdentityConflict
            }
        do {
            _ = try await AccountRetirement(registry: registry).retire(account, reason: mapped)
            return .recorded
        } catch {
            Log.identity.error("a rollback-marker verdict could not be recorded: \(cases: error)")
            return .notRecorded
        }
    }
}

/// The owner's outbound custody (EI 1.7, W7.4 request): `awaitOutboundAllowed` is the identity gate's wait
/// (`IdentityGateObserver.awaitConfirmed()`) followed by a writable custody mirror (`CustodyMirror.state`), and
/// each output's remote step waits for the mirror to record its watermark. It is also the send pipeline's
/// `SendCustody`: the freezing step of an encrypted send runs only while the mirror is writable (DC 12.4), read
/// synchronously from the state the runtime follows.
package final class GateCustody: SendCustody {
    /// The gate.
    private let gate: IdentityGateObserver
    /// The lease's mirror.
    private let mirror: any CustodyMirrorReading
    /// The mirror's state as last published.
    private let mirrorState: Mutex<MirrorState>

    /// The custody of a lease.
    package init(gate: IdentityGateObserver, mirror: any CustodyMirrorReading, initial: MirrorState) {
        self.gate = gate
        self.mirror = mirror
        mirrorState = Mutex(initial)
    }

    /// Follows the mirror's state for the lease (a child of the account runtime): the state now, then the state again
    /// at each change `states` brings. `states` is the mirror's `stateChanges()`, subscribed before the call (when the
    /// lease builds its helpers), so a change after the custody read its initial state is never lost: one before the
    /// subscription shows in the state read here, one after it wakes a later read. Each change is a reason to read the
    /// mirror's state, never the state itself: changes queued between the subscription and the first read are older
    /// than what that read found, and adopting them would step back (a mirror that became writable and then unavailable
    /// again would read unavailable, writable, unavailable), so an encrypted send could freeze while the mirror cannot
    /// be written.
    package func followMirror(_ states: TrackedStream<MirrorState>) async {
        let now = await mirror.state
        mirrorState.withLock { $0 = now }
        for await _ in states {
            let now = await mirror.state
            mirrorState.withLock { $0 = now }
        }
    }

    /// Returns once the gate is confirmed and the mirror writable, or once the waiting task is cancelled. A gate read
    /// that fails is no answer: the gate's wait reads again (`IdentityGateObserver.awaitConfirmed()`), so outbound crypto
    /// never runs before the gate is confirmed for this boot session, whatever the mirror says. Once the gate is confirmed
    /// it subscribes to the mirror's changes before it reads the mirror's state, so a mirror that turns writable between
    /// the two wakes the wait: read first, the change would go to no one, and the wait would last until the next change,
    /// which may never come in the lease (key uploads, key claims, to-device sends and channel repairs wait here). Each
    /// change is a reason to read the state again, never the state itself: changes queued before the first read are
    /// older than what it found.
    package func awaitOutboundAllowed() async {
        guard case .confirmed = await gate.awaitConfirmed() else {
            return
        }
        let changes = mirror.stateChanges()
        if case .writable = await mirror.state {
            return
        }
        for await _ in changes {
            if case .writable = await mirror.state {
                return
            }
        }
    }

    /// Returns once the Keychain item records `watermark`.
    package func awaitMirrored(_ watermark: CustodyWatermark) async -> MirrorReadiness {
        switch await mirror.ensure(atLeast: watermark) {
        case .mirrored: .mirrored
        case .leaseEnded: .leaseEnded
        case .cancelled: .cancelled
        }
    }

    /// Whether the mirror can be written now.
    package func availability() -> MirrorAvailability {
        switch mirrorState.withLock({ $0 }) {
        case .writable: .writable
        case .unavailable, .itemLost: .unavailable
        }
    }
}

/// What `GateCustody` reads of the lease's custody mirror (`CustodyMirror`, EI 1.7): its state, its state changes and
/// the wait for a watermark. Tests stand in a mirror whose state changes at an exact step of the custody's wait.
package protocol CustodyMirrorReading: Sendable {
    /// `writable`, or why the last write failed, until the next success.
    var state: MirrorState { get async }
    /// The states from now on, each time the state changes.
    func stateChanges() -> TrackedStream<MirrorState>
    /// Returns once the item records `watermark` or more, the lease ended or the calling task was cancelled.
    func ensure(atLeast watermark: CustodyWatermark) async -> MirrorWait
}

/// The lease's mirror, as `GateCustody` reads it.
extension CustodyMirror: CustodyMirrorReading {}

/// The conformance FabricRuntime gives `SecretStorageEditing` (EI 5.2 D8; reference code of W8.2): DC's
/// `SharedDocumentEditor` for the requests and `SharedDocumentMerge` over DC's secret-storage patches for the rules
/// (DC 13.3), so EI's patches are merged exactly as DC writes them. A `m.key_backup` write also carries this device's
/// mark (`KeyBackupWriterMark`), so the settings can tell this Mac's `enabled: false` from another device's.
package struct SharedDocumentSecretEditor: SecretStorageEditing {
    /// DC's editor of the account's documents.
    private let editor: SharedDocumentEditor
    /// This device, which the `m.key_backup` mark names.
    private let device: DeviceId

    /// An editor over `editor` for `device`.
    package init(editor: SharedDocumentEditor, device: DeviceId) {
        self.editor = editor
        self.device = device
    }

    /// `GET` the document; 404 is `.absent`.
    package func fetchLatest(_ document: SecretStorageDocument, trace: TraceID) async throws(RemoteFailure) -> DocumentCopy {
        guard let key = try? EventType(document.eventType) else {
            throw .classified(.localFault)
        }
        switch try await editor.fetchLatest(.globalAccountData(key), trace: trace) {
        case .absent: return .absent
        case .present(let object): return .present(object)
        }
    }

    /// DC 13.3's merge of the patch.
    package func merge(_ patch: SecretStoragePatch, onto latest: DocumentCopy) -> PatchMerge {
        guard let edit = Self.edit(for: patch) else {
            return .preconditionFailed
        }
        switch SharedDocumentMerge.merge(edit, onto: Self.document(latest), policy: .waitForUser) {
        case .write(.content(let content)):
            guard case .keyBackup(let preference) = patch else {
                return .write(DocumentWrite(content: content))
            }
            return .write(DocumentWrite(content: KeyBackupWriterMark.marking(content, preference, by: device)))
        case .alreadyApplied: return .alreadyApplied
        case .needsAttention: return .needsAttention
        case .preconditionFailed, .write(.pushRule), .write(.tag): return .preconditionFailed
        }
    }

    /// `PUT` the frozen content once.
    package func put(_ write: DocumentWrite, to document: SecretStorageDocument, trace: TraceID) async throws(RemoteFailure) {
        guard let key = try? EventType(document.eventType) else {
            throw .classified(.localFault)
        }
        try await editor.put(.content(write.content), to: .globalAccountData(key), trace: trace)
    }

    /// DC 13.2's read-back check.
    package func isApplied(_ patch: SecretStoragePatch, in latest: DocumentCopy) -> Bool {
        guard let edit = Self.edit(for: patch) else {
            return false
        }
        return SharedDocumentMerge.isEffectPresent(edit, in: Self.document(latest))
    }

    /// DC's edit for EI's patch.
    private static func edit(for patch: SecretStoragePatch) -> KeyedDocumentEdit? {
        do {
            switch patch {
            case .describeKey(let id, let description):
                return try KeyedDocumentEdit(.secretStorageKey(try SecretStorageKeyID(id.rawValue), .describeKey(description)))
            case .clearKey(let id, let written):
                return try KeyedDocumentEdit(.secretStorageKey(try SecretStorageKeyID(id.rawValue), .clearKey(written: written)))
            case .secret(let name, let change):
                let addition = try change.addition.map { copy in
                    SecretCopy(keyID: try SecretStorageKeyID(copy.keyId.rawValue), encrypted: copy.encrypted)
                }
                let removals = Set(try change.removals.map { try SecretStorageKeyID($0.rawValue) })
                let expected = try change.expected.map { expectation in
                    ExpectedSecretEntry(keyID: try SecretStorageKeyID(expectation.keyId.rawValue), acceptable: expectation.acceptable)
                }
                return try KeyedDocumentEdit(.secret(name, try SecretPatch(addition: addition, removals: removals, expected: expected)))
            case .defaultKey(.unconditional(let to)):
                return try KeyedDocumentEdit(.defaultKey(.switchDefault(to: try SecretStorageKeyID(to.rawValue))))
            case .defaultKey(.compareAndSet(let expected, let to)):
                let expectation: ExpectedDefaultKey =
                    switch expected {
                    case .none: .none
                    case .key(let id): .key(try SecretStorageKeyID(id.rawValue))
                    }
                return try KeyedDocumentEdit(.defaultKey(.compareAndSwitch(expected: expectation, to: try SecretStorageKeyID(to.rawValue))))
            case .keyBackup(.enabled):
                return try KeyedDocumentEdit(.keyBackup(.set(.enabled)))
            case .keyBackup(.disabled):
                return try KeyedDocumentEdit(.keyBackup(.set(.disabled)))
            }
        } catch {
            return nil
        }
    }

    /// The copy in DC's form.
    private static func document(_ copy: DocumentCopy) -> LatestDocument {
        switch copy {
        case .absent: .absent
        case .present(let object): .present(object)
        }
    }
}

/// The conformance FabricRuntime gives `BackupVersionRecording` (EI 1.27; W8.2's request): W8.3's `backup_state`
/// writer and restore starter. A version an identity operation adopts was created or chosen with the backup key in
/// hand, so its trust is `keyMatchesTrustedKey`; adopting a version other than the one held advances the generation,
/// so every stored session becomes eligible for upload to it. A restore replaces the version's `restore_progress` rows
/// with fresh pending ones, which the app's `e2ee.backupRestore` drains.
package struct BackupJobs: BackupVersionRecording {
    /// A recorder.
    package init() {}

    /// Records `version` as the one uploads go to.
    package func adopt(_ version: AdoptedBackupVersion, in txn: inout WriteTransaction) throws(StoreFailure) {
        let known: KnownBackupVersion
        do {
            known = try KnownBackupVersion(version: try BackupVersion(version.version.rawValue), rawAuthData: JSONValue.object(version.authData).encoded())
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "adopted backup version does not decode"))
        }
        try BackupStateStore.recordRead(.known(known), trust: .keyMatchesTrustedKey, in: &txn)
    }

    /// Starts a full restore of `version` afresh.
    package func startRestore(of version: BackupVersionID, in txn: inout WriteTransaction) throws(StoreFailure) {
        let backup: BackupVersion
        do {
            backup = try BackupVersion(version.rawValue)
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "restore version does not decode"))
        }
        try RestoreProgressStore.restart(backup, in: &txn)
    }
}
