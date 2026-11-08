import FabricAPI
import FabricAccount
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// The device bootstrap checklist against tuwunel (EI 1.12; auth report A7): setup interrupted after login
/// resumes at the next launch. L1: tuwunel stores the device keys and lists them in `/keys/query`.
@Suite(.scratchDirectory)
struct DeviceBootstrapIntegrationTests {
    /// The first key upload of a new device meets a 500 and the process is killed before the retry: the failed attempt
    /// is committed exactly once and the engine's one retry timer waits the kind's backoff for attempt 1. At the next
    /// launch the checklist, evaluated again, finds the same upload intent still driving `deviceKeysPublished`
    /// (no second upload is queued), the new owner's engine sends the same bytes at once, with the clocks unmoved (a
    /// retry delay lives only in the killed engine's memory, and a new engine's acquisition makes the intent due),
    /// tuwunel lists the device with identical keys, and the next evaluation marks the item done.
    @Test
    func firstKeysUpload500ThenKilledStillUploads() async throws {
        try await E2EEScenario.with { scenario in
            // Arrange
            let uploads = ProxyMatch(method: .post, path: "^/_matrix/client/v3/keys/upload$")
            _ = try await scenario.proxy.addRule(
                uploads, .replace(ReplacementResponse(status: 500, body: .json(["errcode": "M_UNKNOWN"])), forward: .never), times: 1)
            let drivers = BootstrapDrivers([DeviceKeysDriver(creator: scenario.device.creator)])
            let atLogin = try await scenario.device.store.write { txn throws(StoreFailure) in
                try DeviceBootstrap.seed(in: &txn)
                return try DeviceBootstrap.evaluate(with: drivers, in: &txn)
            }
            guard case .inProgress(let upload) = atLogin[.deviceKeysPublished] else {
                Issue.record("the checklist started no upload: \(atLogin[.deviceKeysPublished])")
                return
            }
            let attempted = try await scenario.device.runUntilAttempted(upload, on: scenario.clocks)
            let killedAt = scenario.clocks.continuous.now

            // Act
            let atRelaunch = try await scenario.device.store.write { txn throws(StoreFailure) in
                try DeviceBootstrap.evaluate(with: drivers, in: &txn)
            }
            try await scenario.device.settle()
            let afterUpload = try await scenario.device.store.write { txn throws(StoreFailure) in
                try DeviceBootstrap.evaluate(with: drivers, in: &txn)
            }

            // Assert
            let bodies = scenario.sender.requests(.uploadKeys).map(\.body)
            let keys = try await scenario.device.keys()
            let listed = try await scenario.listedEd25519(of: scenario.alice)
            #expect(attempted.attempts == 1)
            #expect(attempted.retryDelays == [RetryPolicy.backoff(profile: UploadKeysKind.profile, attempt: .first, jitter: .none)])
            #expect(scenario.clocks.continuous.now == killedAt)
            #expect(atRelaunch[.deviceKeysPublished] == .inProgress(upload))
            #expect(afterUpload[.deviceKeysPublished] == .done)
            #expect(bodies.count == 2)
            #expect(bodies.first == bodies.last)
            #expect(try Base64.decode(listed) == keys.ed25519.bytes)
            #expect(afterUpload[.agentRegistered] == .reportedElsewhere)
        }
    }
}

/// The `deviceKeysPublished` driver as FabricRuntime wires it over FabricE2EE (W9.1): done once the device keys
/// are published, driven by the one live `e2ee.uploadKeys` intent.
struct DeviceKeysDriver: BootstrapItemDriver {
    /// Creates (or finds) the upload intent.
    let creator: IntentCreator

    /// `deviceKeysPublished`.
    var item: BootstrapItem { .deviceKeysPublished }

    /// Met when `olm_account.device_keys_state` is `published`.
    func condition(in txn: borrowing WriteTransaction) throws(StoreFailure) -> BootstrapCondition {
        guard case .found(let account) = try OlmAccountStore.account(in: txn), case .published = account.deviceKeysState else {
            return .unmet
        }
        return .met
    }

    /// The live upload, or a new one.
    func start(in txn: inout WriteTransaction) throws(StoreFailure) -> BootstrapStart {
        switch try KeyMaintenance(creator: creator).requestUpload(.replenish(.asNeeded), in: &txn) {
        case .inserted(let id), .alreadyLive(let id), .alreadyPresent(let id): .intent(id)
        }
    }
}

/// Bootstrap helpers of the E2EE scenario.
extension E2EEScenario {
    /// The Ed25519 key tuwunel lists for `account`'s device, asked by another user.
    func listedEd25519(of account: TestAccount) async throws -> String {
        let observer = try await register("observer")
        let response = try await server.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/keys/query",
                body: ["device_keys": [JSONKey(account.userID.rawValue): .array([])]]),
            as: observer
        ).requiring(status: 200..<300, path: "keys/query")
        let device = try response.document().root.member("device_keys")[JSONKey(account.userID.rawValue)]?[JSONKey(account.deviceID.rawValue)]
        guard let key = try device?.member("keys")[JSONKey("ed25519:\(account.deviceID.rawValue)")]?.string() else {
            throw LogoutScenarioError.registry
        }
        return key
    }
}

/// Bootstrap helpers of the E2EE device.
extension E2EEDevice {
    /// Runs an engine on the store's clocks (`clocks`, whose time source the store holds) as their tracked work until
    /// `intent` has a failed attempt committed, waits until that work is idle (the retry timer parked), reads the
    /// attempts and the delays of the engine's retry timers, then stops the engine as a kill would.
    func runUntilAttempted(_ intent: IntentID, on clocks: TestTimeSource) async throws -> AttemptedIntent {
        let engine = IntentEngine(
            writer: store.writer, readers: store.readers, feed: store.feed, kinds: kinds, conditions: AlwaysOnline(), time: store.time,
            jitter: .none)
        let attempted: Result<AttemptedIntent, any Error>
        do {
            _ = try await engine.runUntilQuiescent()
            let store = store
            let attempts = try await PendingWaits.shared.awaiting("the upload failed once") {
                () async throws(CommitWaitFailure<any Error>) -> Int64 in
                try await CommitWait.until(feed: store.feed, idle: clocks.activity) { () async throws -> Int64? in
                    let header = try await store.read { txn throws(StoreFailure) in try IntentRecords.header(of: intent, in: txn) }
                    guard case .found(let row) = header, row.attempts >= 1 else {
                        return nil
                    }
                    return row.attempts
                }
            }
            _ = await PendingWaits.shared.awaiting("the engine's work goes idle after the failed attempt") { await clocks.activity.idle() }
            let retries = clocks.sleepers.filter { $0.label == "work.intent.retryTimer" }.map { sleeper in
                sleeper.deadline - clocks.clock(of: sleeper.clock).now.offset
            }
            attempted = .success(AttemptedIntent(attempts: attempts, retryDelays: retries))
        } catch {
            attempted = .failure(error)
        }
        await engine.stop()
        return try attempted.get()
    }
}

/// What the killed engine left: the attempts its failed attempt committed and the delays its retry timers waited.
struct AttemptedIntent: Sendable, Equatable {
    /// `intents.attempts` once the failure was committed.
    let attempts: Int64
    /// How far each parked `work.intent.retryTimer` was from its deadline when the engine was stopped.
    let retryDelays: [Duration]
}
