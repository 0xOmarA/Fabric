import FabricAccount
import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestTime
import FabricWork
import Foundation
import Synchronization

/// W6.2's `EncryptionUnit` whose store can be closed, copied as a volume snapshot copies it, put back and
/// reopened by a new owner, with `e2ee.confirmIdentity` registered over a marker held in memory and the
/// identity gate, for the boot-change containment test (EI 1.7).
enum SnapshotUnit {
    /// Closes `unit`'s writer, so its store can be copied or replaced.
    static func close(_ unit: EncryptionUnit) async {
        await unit.core.writer.release()
    }

    /// Copies `unit`'s closed store directory.
    static func snapshot(_ unit: EncryptionUnit) throws -> URL {
        let copy = try TestScratch.newFolder(named: "volume-snapshot").appending(path: "store", directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: unit.core.writer.store.paths.directory, to: copy)
        return copy
    }

    /// Puts the copy back in place of `unit`'s closed store.
    static func restore(_ copy: URL, into unit: EncryptionUnit) throws {
        let directory = unit.core.writer.store.paths.directory
        try FileManager.default.removeItem(at: directory)
        try FileManager.default.copyItem(at: copy, to: directory)
    }

    /// A new owner of `unit`'s store: a new lease and writer, the same device, facts and clock, the E2EE core
    /// kinds with `CompleteSharesKind` and `ConfirmIdentityKind` over `marker`.
    static func reopen(_ unit: EncryptionUnit, marker: MemoryMarker) async throws -> ReopenedUnit {
        let location = unit.core.writer.store
        let modules = try SchemaModuleSet.accountStore(AccountSchema.dataCoreModules + [AccountModule.self, E2EEModule.self])
        let keys = CoreSealingKey()
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(location, as: .app, wait: .immediate)
        let feed = ChangeFeed()
        let context = EncryptionContext(
            device: unit.core.own, facts: unit.facts, policy: FixedSharingPolicy(.crossSignedOrIdentityless), homeserverClock: unit.clock, time: ManualTimeSource().timeSource, bounds: ShareBounds(deviceLists: .zero, olmSessions: .zero))
        var kinds = unit.core.kinds
        try kinds.register(CompleteSharesKind(context: context, creator: IntentCreator(kinds: kinds)))
        try kinds.register(ConfirmIdentityKind(marker: marker, retirements: AcceptedRetirements()))
        let creator = IntentCreator(kinds: kinds)
        let core = CoreDevice(
            own: unit.core.own, writer: try FencedWriter(store: location, lease: lease, registry: .empty, sealing: keys, feed: feed),
            readers: try ReaderPool(store: location, connections: ReaderCount(2), profile: .host, sealing: keys), feed: feed, kinds: kinds,
            creator: creator, ingest: CryptoIngest(device: unit.core.own, creator: creator, sources: .detached), time: unit.core.time)
        let reopened = EncryptionUnit(
            core: core, facts: unit.facts, clock: unit.clock, context: context, service: EncryptionService(context: context, creator: creator),
            ingest: core.ingest)
        return ReopenedUnit(unit: reopened, gate: IdentityGate(creator: creator))
    }
}

/// A reopened unit and its gate.
struct ReopenedUnit: Sendable {
    /// The unit.
    let unit: EncryptionUnit
    /// The identity gate over its kinds.
    let gate: IdentityGate

    /// The gate's step of an acquisition in boot session `boot`.
    func acquire(in boot: BootSessionID) async throws -> GateAcquisition {
        let gate = self.gate
        return try await unit.core.write { txn throws(StoreFailure) in try gate.onAcquire(bootSession: boot, evidence: .serverMarker, in: &txn) }
    }

    /// The identity gate's state.
    func gateState() async throws -> IdentityGateState {
        let gate = self.gate
        return try await unit.core.read { txn throws(StoreFailure) in try gate.standing(in: txn) }
    }
}

/// This device's rollback marker held in memory and merged with DC's `advanceMarker` rule (DC 13.3).
final class MemoryMarker: RollbackMarkerEditing {
    /// The device whose marker this is.
    private let device: DeviceId
    /// The document.
    private let document = Mutex(MarkerCopy.absent)

    /// An absent marker for `device`.
    init(device: DeviceId) {
        self.device = device
    }

    /// The document.
    func fetchLatest(trace: TraceID) async throws(RemoteFailure) -> MarkerCopy {
        document.withLock { $0 }
    }

    /// DC 13.3's merge of `advanceMarker`.
    func merge(_ advance: MarkerAdvance, onto latest: MarkerCopy) -> MarkerMerge {
        guard let edit = edit(for: advance) else {
            return .preconditionFailed
        }
        switch SharedDocumentMerge.merge(edit, onto: Self.document(latest), policy: .waitForUser) {
        case .write(.content(let content)): return .write(MarkerWrite(content: content))
        case .alreadyApplied: return .alreadyApplied
        case .write(.pushRule), .write(.tag), .needsAttention, .preconditionFailed: return .preconditionFailed
        }
    }

    /// Stores the content.
    func put(_ write: MarkerWrite, trace: TraceID) async throws(RemoteFailure) {
        document.withLock { $0 = .present(write.content) }
    }

    /// DC 13.2's read-back check.
    func isApplied(_ advance: MarkerAdvance, in latest: MarkerCopy) -> Bool {
        guard let edit = edit(for: advance) else {
            return false
        }
        return SharedDocumentMerge.isEffectPresent(edit, in: Self.document(latest))
    }

    /// The typed patch for `advance`.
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

/// A retirement sink that accepts every retirement (none happens in the containment test).
struct AcceptedRetirements: GateRetirementSink {
    /// Accepts `reason`.
    func record(_ reason: MarkerRetirement) async -> RetirementRecording {
        .recorded
    }
}
