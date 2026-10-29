import FabricCore
import FabricCrypto
import FabricE2EE
import FabricProtocol
import FabricStore
import FabricTestDoubles
import FabricTestTime
import FabricWork
import Foundation

/// A crypto store with an Olm account, the verification service over a homeserver clock that measures elapsed
/// time on a test clock, and `VerificationDeadlines` on the same test clock, for the deadline timer's tests: the
/// test moves time, the timer commits, and no server is involved.
struct DeadlineUnit: Sendable {
    /// Alice's device.
    let own: OwnDevice
    /// The store.
    let store: E2EEStore
    /// The service the timer drives.
    let service: VerificationService
    /// The homeserver clock, fed by `observe`.
    let clock: ObservedHomeserverClock
    /// The continuous clock both the homeserver clock and the timer use.
    let continuous: TestClock
    /// The requesting peer.
    let bob: UserId

    /// A fresh store for `@alice:fabric.test` on `ALICEDEV` with its Olm account and `projections` registered.
    static func make(projections: [any Projection] = []) async throws -> DeadlineUnit {
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let store = try await E2EEStore.create(account: account, projections: projections)
        let own = OwnDevice(user: try UserId("@alice:fabric.test"), device: try DeviceId("ALICEDEV"), account: account)
        let continuous = TestClock()
        var kinds = IntentKindRegistry()
        let sender = FakeRequestSender(time: TimeSource(continuous: continuous, suspending: continuous, activity: continuous.activity))
        try kinds.register(UploadKeysKind(device: own, sender: sender, custody: ImmediateCustody()))
        let creator = IntentCreator(kinds: kinds)
        let clock = ObservedHomeserverClock(continuous: continuous)
        let release = BlockedSendRelease(context: EncryptionContext(device: own, facts: DCRoomFacts(account: own.user), policy: FixedSharingPolicy(.crossSignedOrIdentityless), homeserverClock: clock, time: .system), kinds: kinds)
        let service = VerificationService(device: own, creator: creator, clock: clock, room: UnavailableRoomTransport(), release: release)
        let keys = KeyMaintenance(creator: creator)
        _ = try await store.write { txn throws(StoreFailure) in try keys.createAccount(for: own, in: &txn) }
        return DeadlineUnit(own: own, store: store, service: service, clock: clock, continuous: continuous, bob: try UserId("@bob:fabric.test"))
    }

    /// Runs `body` while the timer under test runs, then cancels the timer and rethrows any failure of its run.
    func withDeadlines<Value: Sendable>(_ body: @Sendable () async throws -> Value) async throws -> Value {
        try await VerificationDeadlines(service: service, writer: store.writer, readers: store.readers, feed: store.feed, time: TimeSource(continuous: continuous, suspending: continuous))
            .running(body)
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

    /// The phase of flow `id`.
    func phase(_ id: String) async throws -> VerificationPhase? {
        let reader = VerificationFlowReader(device: own)
        let flow = try FlowID(id)
        return try await store.read { txn throws(StoreFailure) in try reader.flow(flow, in: txn) }?.phase
    }

    /// Waits, woken by each `trust` commit, until flow `id` is in a phase `matches` accepts; the deadline only
    /// guards against a hang.
    func waitForPhase(_ id: String, _ what: String, _ matches: @escaping @Sendable (VerificationPhase) -> Bool) async throws {
        let subscription = store.feed.subscribe([.trust])
        let unit = self
        let reached = try await Deadline.await(.seconds(20), what) {
            var wakeups = subscription.wakeups.makeAsyncIterator()
            repeat {
                if let phase = try? await unit.phase(id), matches(phase) {
                    return true
                }
            } while await wakeups.next() != nil
            return false
        }
        guard reached else {
            throw DeadlineError.passed(what)
        }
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

/// Running the timer around a test body.
extension VerificationDeadlines {
    /// Runs `body` while `run()` runs in a child task, then cancels the timer and rethrows any failure of its run;
    /// a failure of `body` cancels the timer too.
    func running<Value: Sendable>(_ body: @Sendable () async throws -> Value) async throws -> Value {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await self.run() }
            let value = try await body()
            group.cancelAll()
            try await group.waitForAll()
            return value
        }
    }
}
