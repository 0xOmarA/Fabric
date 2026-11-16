import FabricCore
import FabricCrypto
import FabricE2EE
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestDoubles
import FabricTestTime
import FabricWork
import Foundation
import Synchronization

/// A crypto store with an Olm account, the verification service over a homeserver clock that measures elapsed
/// time on a manual time source, and `VerificationDeadlines` on the same source, for the deadline timer's tests: the
/// test moves time, the timer commits, and no server is involved. The timer runs as a tracked task of the source, so
/// `time.settle()` returns once it has finished its pass and parked, and `parks` says what it parked for.
struct DeadlineUnit: Sendable {
    /// Alice's device.
    let own: OwnDevice
    /// The store.
    let store: E2EEStore
    /// The service the timer drives.
    let service: VerificationService
    /// The homeserver clock, fed by `observe`.
    let clock: ObservedHomeserverClock
    /// The clocks the homeserver clock and the timer use, which the test moves.
    let time: ManualTimeSource
    /// Every park of the timer, in order.
    let parks: DeadlineParks
    /// The requesting peer.
    let bob: UserId

    /// A fresh store for `@alice:fabric.test` on `ALICEDEV` with its Olm account and `projections` registered.
    static func make(projections: [any Projection] = []) async throws -> DeadlineUnit {
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let store = try await E2EEStore.create(account: account, projections: projections)
        let own = OwnDevice(user: try UserId("@alice:fabric.test"), device: try DeviceId("ALICEDEV"), account: account)
        let time = ManualTimeSource()
        var kinds = IntentKindRegistry()
        let sender = FakeRequestSender(time: time.timeSource)
        try kinds.register(UploadKeysKind(device: own, sender: sender, custody: ImmediateCustody()))
        let creator = IntentCreator(kinds: kinds)
        let clock = ObservedHomeserverClock(continuous: time.continuous)
        let release = BlockedSendRelease(
            context: EncryptionContext(
                device: own, facts: DataCoreRoomFacts(account: own.user), policy: FixedSharingPolicy(.crossSignedOrIdentityless), homeserverClock: clock,
                time: time.timeSource),
            kinds: kinds)
        let service = VerificationService(device: own, creator: creator, clock: clock, room: UnavailableRoomTransport(), release: release)
        let keys = KeyMaintenance(creator: creator)
        _ = try await store.write { txn throws(StoreFailure) in try keys.createAccount(for: own, in: &txn) }
        return DeadlineUnit(
            own: own, store: store, service: service, clock: clock, time: time, parks: DeadlineParks(), bob: try UserId("@bob:fabric.test"))
    }

    /// Runs `body` while the timer under test runs as a tracked task, first parked after its first pass; then cancels
    /// the timer, waits for it to end and rethrows any failure of its run.
    func withDeadlines<Value: Sendable>(_ body: @Sendable () async throws -> Value) async throws -> Value {
        let deadlines = VerificationDeadlines(
            service: service, writer: store.writer, readers: store.readers, feed: store.feed, time: time.timeSource, observation: .observed(parks))
        let timer = time.activity.root("test.verificationDeadlines") { () async -> Result<Void, StoreFailure> in
            do throws(StoreFailure) {
                try await deadlines.run()
                return .success(())
            } catch {
                return .failure(error)
            }
        }
        await time.settle()
        let value: Value
        do {
            value = try await body()
        } catch {
            timer.cancel()
            _ = await timer.value
            throw error
        }
        timer.cancel()
        try await timer.value.get()
        return value
    }

    /// Stores a request bob's device sent, which waits for the user, with its deadline at `expiresAt`.
    func storeRequest(_ id: String, expiresAt: ServerInstant) async throws {
        try await store(
            id, role: .responder, peer: bob, device: try DeviceId("BOBDEV"),
            phase: .requested(
                RequestInfo(
                    ourMethods: VerificationMachine.supportedMethods, theirMethods: [.sasV1], targets: [], origin: .received(requestedAt: 0), buffered: [])),
            expiresAt: expiresAt)
    }

    /// Stores a self-verification of this device by `verifier` that waits for `requested` secrets, `received`
    /// already stored, with its deadline at `expiresAt`.
    func storeAwaitingSecrets(
        _ id: String, verifier: DeviceId, requested: [SecretName], received: [SecretName], selfSignature: SelfSignature, expiresAt: ServerInstant
    ) async throws {
        let subjects = VerifiedSubjects(user: own.user, device: verifier, masterKey: nil)
        try await store(
            id, role: .initiator, peer: own.user, device: verifier,
            phase: .awaitingSecrets(PendingSecrets(subjects: subjects, requested: requested, received: received, selfSignature: selfSignature)),
            expiresAt: expiresAt)
    }

    /// Commits an empty transaction, as the first sync segment of a lease commits after its response.
    func commitSomething() async throws {
        try await store.write { _ throws(StoreFailure) in }
    }

    /// The phase of flow `id`.
    func phase(_ id: String) async throws -> VerificationPhase? {
        let reader = VerificationFlowReader(device: own)
        let flow = try FlowID(id)
        return try await store.read { txn throws(StoreFailure) in try reader.flow(flow, in: txn) }?.phase
    }

    /// Writes one flow.
    private func store(
        _ id: String, role: FlowRole, peer: UserId, device: DeviceId, phase: VerificationPhase, expiresAt: ServerInstant
    ) async throws {
        let flow = StoredFlow(
            identity: FlowIdentity(id: try FlowID(id), transport: .toDevice, role: role, peerUser: peer, peerDevice: device, pinned: nil),
            state: VerificationFlowState(phase: phase, seen: []), startedAt: expiresAt.advanced(by: .seconds(-600)), expiresAt: expiresAt,
            secrets: try FlowSecrets.generate())
        let owner = own.user
        try await store.write { txn throws(StoreFailure) in try VerificationFlowStore.save(flow, own: owner, in: &txn) }
    }
}

/// The parks a deadline timer reported, in order: after `settle()` the last one is where the timer waits now.
final class DeadlineParks: DeadlinesObserver {
    /// The parks so far.
    private let recorded = Mutex<[DeadlinePark]>([])

    /// None yet.
    init() {}

    /// Every park so far, oldest first.
    var all: [DeadlinePark] {
        recorded.withLock { $0 }
    }

    /// Records one park.
    func timerParks(_ park: DeadlinePark) {
        recorded.withLock { $0.append(park) }
    }
}
