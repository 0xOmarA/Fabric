import CryptoKit
import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricStore
import FabricSync
import FabricTestDoubles
import FabricTestScratch
import FabricTestStore
import FabricTestTime
import FabricWork
import Foundation
import Synchronization

/// One Fabric device of alice as the account runtime holds it across launches (EI 1.7, PN 1.3.2): a store bound
/// to a sealing-key item in a Keychain double, on a Mac whose boot session and host the test switches, with an
/// `active` registry row. `acquire()` plays the ownership coordinator: the custody check first (a retired
/// verdict is recorded in the registry and nothing is opened), then a writer, the custody mirror, the kinds
/// with the gate's custody, `IdentityGate.onAcquire` in the first fenced transaction and the bootstrap
/// checklist's `identityGateConfirmed` item. `release()` ends the owner as a yield does: the mirror finishes,
/// then the writer closes.
final class GateDevice: Sendable {
    /// The device.
    let own: OwnDevice
    /// The data root.
    let paths: FabricPaths
    /// The account's store.
    let location: StoreLocation
    /// The store's modules.
    let modules: SchemaModuleSet
    /// The Keychain.
    let keychain: MemoryKeychain
    /// The sealing-key item.
    let item: KeychainItemName
    /// The custodian over the Keychain double.
    let custodian: KeyCustodian
    /// This Mac.
    let host: SwitchableHost
    /// The registry.
    let registry: AccountRegistry
    /// The request sender of every kind and the test sync.
    let sender: any RequestSender
    /// The homeserver as Fabric knows it.
    let homeserver: HomeserverURL
    /// The homeserver clock every owner's encryption service reads, fed by the test syncs and measured on `time`.
    let clock: ObservedHomeserverClock
    /// The clocks of every owner and the scenario's coordinator, which only `driver` moves.
    let time: ManualTimeSource
    /// Runs every owner's engine and sends to their outcomes and logs each advance of `time`.
    let driver: OutcomeDriver
    /// The current owner.
    private let current = Mutex<GateOwner?>(nil)
    /// The last applied `next_batch`, kept across owners as the store's sync position would be.
    let position = Mutex<SyncToken?>(nil)

    /// A device from its parts.
    private init(
        own: OwnDevice, paths: FabricPaths, modules: SchemaModuleSet, keychain: MemoryKeychain, item: KeychainItemName,
        custodian: KeyCustodian, host: SwitchableHost, registry: AccountRegistry, sender: any RequestSender, homeserver: HomeserverURL,
        time: ManualTimeSource
    ) {
        self.own = own
        self.paths = paths
        location = StoreLocation(root: paths, account: own.account)
        self.modules = modules
        self.keychain = keychain
        self.item = item
        self.custodian = custodian
        self.host = host
        self.registry = registry
        self.sender = sender
        self.homeserver = homeserver
        self.time = time
        driver = OutcomeDriver(time: time)
        clock = ObservedHomeserverClock(continuous: time.continuous)
    }

    /// Creates the store as login does (EI 1.9) on `time`: the sealing-key item, the binding with the gate pending in
    /// the current boot session, the Olm account with its first upload queued, and the registry row moved to
    /// `active`. The custodian's deadlines run on clocks of their own that nothing moves, so no custody deadline is
    /// ever among the sleepers a drive looks at.
    static func create(own: OwnDevice, homeserver: HomeserverURL, sender: any RequestSender, time: ManualTimeSource) async throws -> GateDevice {
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "gate"))
        let modules = try SchemaModuleSet.accountStore(AccountSchema.dataCoreModules + [AccountModule.self, E2EEModule.self])
        let keychain = MemoryKeychain()
        let namespace = KeychainNamespace.testRun("w74-gate")
        let custodian = KeyCustodian(backend: keychain, namespace: namespace, time: ManualTimeSource().timeSource)
        let registry = try await AccountRegistry.open(paths, writer: .app, profile: .host, signals: QuietGateSignals())
        let device = GateDevice(
            own: own, paths: paths, modules: modules, keychain: keychain, item: namespace.sealingKeyItem(own.account),
            custodian: custodian, host: SwitchableHost(), registry: registry, sender: sender, homeserver: homeserver, time: time)
        try await device.bind()
        try await device.register(homeserver: homeserver)
        return device
    }

    /// The context of a test write, stamped on the device's continuous clock.
    var commitContext: CommitContext {
        let now = time.timeSource.continuousNow
        return CommitContext(attention: .none, now: now, receivedAt: now)
    }

    /// The current owner.
    var owner: GateOwner {
        get throws {
            guard let owner = current.withLock({ $0 }) else {
                throw GateDeviceError.noOwner
            }
            return owner
        }
    }

    /// Acquires the store as the ownership coordinator does; a verdict other than `usable` opens nothing, and a
    /// retired one is recorded in the registry.
    @discardableResult
    func acquire() async throws -> GateAcquisitionResult {
        let custody = StoreCustody(custodian: custodian, host: host, bindings: StoreBindingReader(profile: .host), root: paths)
        let verdict = await custody.check(own.account, deadline: .launch)
        guard case .usable(let identity) = verdict else {
            if case .retired(let reason) = verdict {
                _ = try await AccountRetirement(registry: registry).retire(own.account, reason: reason)
            }
            return .refused(verdict)
        }
        let owner = try await GateOwner.start(device: self, identity: identity)
        current.withLock { $0 = owner }
        let gate = owner.gate
        let boot = try host.bootSessionID()
        let acquisition = try await owner.write { txn throws(StoreFailure) in
            let acquisition = try gate.onAcquire(bootSession: boot, evidence: .serverMarker, in: &txn)
            if case .pending = try gate.standing(in: txn) {
                _ = try gate.startConfirmation(in: &txn)
            }
            return acquisition
        }
        return .owned(acquisition)
    }

    /// Acquires the store and, once owned, lets the owner run as the runtime would: the gate's confirmation
    /// first while the gate is pending, then, with the gate confirmed, every pending intent.
    @discardableResult
    func acquireAndRun() async throws -> GateAcquisitionResult {
        let result = try await acquire()
        guard case .owned = result else {
            return result
        }
        let owner = try self.owner
        let gate = owner.gate
        let pending = try await owner.write { txn throws(StoreFailure) -> IntentID? in
            guard case .pending = try gate.standing(in: txn) else {
                return nil
            }
            return try gate.startConfirmation(in: &txn)
        }
        if let confirmation = pending {
            _ = try await owner.outcome(of: confirmation)
        }
        if case .confirmed = try await owner.binding().gate {
            try await owner.settle()
        }
        return result
    }

    /// Ends the owner: the mirror finishes its write, then the writer closes and the readers go.
    func release() async {
        guard let owner = current.withLock({ state -> GateOwner? in
            defer { state = nil }
            return state
        }) else {
            return
        }
        await owner.stop()
    }

    /// The account's registry stage.
    func stage() async throws -> AccountStage {
        guard case .found(let row) = try await registry.account(own.account) else {
            throw GateDeviceError.registry
        }
        return row.stage
    }

    /// The Keychain item's watermark (its last eight bytes, big-endian).
    var keychainWatermark: UInt64? {
        keychain.value(of: item).map { $0.suffix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) } }
    }

    /// A copy of the store directory, taken while no owner holds it.
    func snapshotStore(named name: String) throws -> FolderSnapshot {
        try FolderSnapshot.take(location.paths.directory, named: name)
    }

    /// Puts a store copy back in place, as a backup restore does.
    func restoreStore(_ snapshot: FolderSnapshot) throws {
        try snapshot.restore(to: location.paths.directory)
        position.withLock { $0 = nil }
    }

    /// The SHA-256 of the store file and its write-ahead log, which hold every committed transaction.
    func storeDigest() throws -> String {
        let files = [location.paths.store, URL(filePath: location.paths.store.path(percentEncoded: false) + "-wal")]
        let data = try files.filter { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }.map { try Data(contentsOf: $0) }
        return SHA256.hash(data: data.reduce(Data(), +)).map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
    }

    /// Writes the store, its binding, the Olm account and the item.
    private func bind() async throws {
        let storeID = try AccountStoreFile.create(location, modules: modules, creator: .app)
        let keyBytes = (0..<32).map { UInt8(($0 * 11 + 5) % 256) }
        let keyCheck = Array(
            HMAC<SHA256>.authenticationCode(for: Array("fabric.sealing.check".utf8) + storeID.bytes, using: SymmetricKey(data: keyBytes)))
        keychain.place(item, bytes: [1] + storeID.bytes + keyBytes + Array(repeating: 0, count: 8))
        let custody = StoreCustody(custodian: custodian, host: host, bindings: StoreBindingReader(profile: .host), root: paths)
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(location, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: location, lease: lease, registry: .empty, sealing: custodian.sealingKey(for: own.account), feed: ChangeFeed())
        let binding = NewIdentityBinding(
            storeID: storeID, userId: own.user, deviceId: own.device, hostUUID: try host.hostUUID(), keyCheck: try KeyCheck(bytes: keyCheck),
            bootSession: try host.bootSession(), build: BuildIdentity.buildNumber)
        _ = try await writer.write(.commandImport(TraceID.random()), context: commitContext) { txn throws(StoreFailure) in
            try IdentityBindingRecord.create(binding, in: &txn)
        }
        guard case .usable = await custody.check(own.account, deadline: .launch) else {
            await writer.release()
            throw GateDeviceError.custody
        }
        let own = self.own
        let readers = try ReaderPool(store: location, connections: ReaderCount(1), profile: .host, sealing: custodian.sealingKey(for: own.account))
        let keys = KeyMaintenance(creator: IntentCreator(kinds: try GateOwner.creationKinds(own: own, sender: sender, readers: readers)))
        _ = try await writer.write(.commandImport(TraceID.random()), context: commitContext) { txn throws(StoreFailure) in
            _ = try keys.createAccount(for: own, in: &txn)
        }
        await writer.release()
    }

    /// Registers the account and moves it to `active`, as account creation does.
    private func register(homeserver: HomeserverURL) async throws {
        let row = try await registry.create(
            NewRegistration(key: own.account, userId: own.user, deviceId: own.device, homeserver: homeserver))
        guard case .applied(let storing) = try await registry.transition(own.account, from: row.sequence, to: .creating(.creatingStore)),
            case .applied = try await registry.transition(own.account, from: storing.sequence, to: .active)
        else {
            throw GateDeviceError.registry
        }
    }
}

/// What an acquisition did.
enum GateAcquisitionResult: Sendable, Equatable {
    /// The custody check refused the store; nothing was opened.
    case refused(CustodyVerdict)
    /// The store is owned; the gate's step found this.
    case owned(GateAcquisition)
}

/// A device step that did not reach the state the tests start from.
enum GateDeviceError: Error {
    /// The custody check did not find the new store usable.
    case custody
    /// The registry did not hold the row as expected.
    case registry
    /// No owner holds the store.
    case noOwner
    /// A send did not go out.
    case notSent(String)
}

extension GateConfirmation {
    /// The confirmation intent of a member's boot-session change, `nil` for a guest's local confirmation.
    var intent: IntentID? {
        guard case .intent(let id) = self else {
            return nil
        }
        return id
    }
}
