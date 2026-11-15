import FabricAPI
import FabricCore
@testable import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Synchronization
import Testing

/// A refused key upload (EI 1.13): the server's refusal of one batch never stops key upkeep. The refused batch's keys stay
/// with their private halves, and a new batch under new key IDs follows after a pause of one minute that doubles up to an
/// hour, measured on the engine's clock. Before this, one refusal failed the intent with its batch still `uploading`,
/// and no refill or fallback rotation was ever planned again.
@Suite(.scratchDirectory)
struct KeyUploadRefusalTests {
    /// The device's first upload is refused once: nothing more is sent a millisecond before the minute is over, and at the
    /// minute a new batch goes out with the device keys, 50 one-time keys and a fallback key, none of them under an ID the
    /// refused batch used. The refused batch's keys stay with their private halves, published, and the intent ends.
    @Test func refusedFirstUploadIsFollowedByANewBatchAfterAMinute() async throws {
        // Arrange
        let time = ManualTimeSource()
        let server = RefusingKeyServer(refusals: 1, time: time.timeSource)
        let unit = try await CoreUnitStore.make(sender: server)
        try await Self.createAccount(in: unit)
        let engine = try Self.engine(over: unit, on: time)

        // Act
        _ = try await engine.runUntilQuiescent()
        let afterRefusal = server.bodies
        let liveAfterRefusal = try await unit.intents(of: UploadKeysKind.id)
        let keptAfterRefusal = try await Self.ids(.oneTime, .published, in: unit)
        await time.advance(by: UploadKeysKind.firstRefusalPause - .milliseconds(1))
        _ = try await engine.runUntilQuiescent()
        let justBefore = server.bodies.count
        await time.advance(by: .milliseconds(1))
        _ = try await engine.runUntilQuiescent()
        let bodies = server.bodies
        let liveAtTheEnd = try await unit.intents(of: UploadKeysKind.id)
        let published = try await Self.ids(.oneTime, .published, in: unit)
        let deviceKeys = try await unit.read { txn throws(StoreFailure) in try OlmAccountStore.account(in: txn) }
        await engine.stop()

        // Assert
        #expect(afterRefusal.count == 1)
        #expect(liveAfterRefusal == 1)
        #expect(keptAfterRefusal.count == 50)
        #expect(justBefore == 1)
        try #require(bodies.count == 2)
        let refused = try UploadBody(bodies[0])
        let next = try UploadBody(bodies[1])
        #expect(next.hasDeviceKeys)
        #expect(next.oneTimeKeys.count == 50)
        #expect(next.fallbackKeys.count == 1)
        #expect(Set(next.oneTimeKeys + next.fallbackKeys).isDisjoint(with: refused.oneTimeKeys + refused.fallbackKeys))
        #expect(Set(published) == Set(refused.oneTimeKeys + next.oneTimeKeys))
        #expect(liveAtTheEnd == 0)
        if case .found(let account) = deviceKeys {
            #expect(account.deviceKeysState == .published)
        } else {
            Issue.record("no Olm account")
        }
    }

    /// Three refusals in a row: the pauses are one, two and four minutes, each held to the millisecond, and the fourth
    /// batch, which the server stores, ends the intent.
    @Test func refusalsInARowWaitAGrowingPause() async throws {
        // Arrange
        let time = ManualTimeSource()
        let server = RefusingKeyServer(refusals: 3, time: time.timeSource)
        let unit = try await CoreUnitStore.make(sender: server)
        try await Self.createAccount(in: unit)
        let engine = try Self.engine(over: unit, on: time)
        var counts: [Int] = []

        // Act
        _ = try await engine.runUntilQuiescent()
        counts.append(server.bodies.count)
        for pause in [Duration.seconds(60), .seconds(120), .seconds(240)] {
            await time.advance(by: pause - .milliseconds(1))
            _ = try await engine.runUntilQuiescent()
            counts.append(server.bodies.count)
            await time.advance(by: .milliseconds(1))
            _ = try await engine.runUntilQuiescent()
            counts.append(server.bodies.count)
        }
        let live = try await unit.intents(of: UploadKeysKind.id)
        let ids = try server.bodies.map { body in Set(try UploadBody(body).oneTimeKeys) }
        await engine.stop()

        // Assert
        #expect(counts == [1, 1, 2, 2, 3, 3, 4])
        #expect(live == 0)
        #expect(Set(ids.flatMap { $0 }).count == 200)
    }

    /// The pace: a minute after the first refusal, doubling, an hour at most however many refusals came.
    @Test func pauseDoublesFromAMinuteToAnHour() {
        // Arrange
        let refusals = [1, 2, 3, 6, 7, 8, 1_000]

        // Act
        let pauses = refusals.map(UploadKeysKind.pause(afterRefusals:))

        // Assert
        #expect(pauses == [.seconds(60), .seconds(120), .seconds(240), .seconds(1_920), .seconds(3_600), .seconds(3_600), .seconds(3_600)])
    }

    /// What a refusal plans next: a refused confirmation asks again, a refused batch that carried a fallback key carries
    /// a new one even when the refused key is kept as published, a batch without one keeps its purpose; each counts the
    /// refusal and pauses by it.
    @Test func refusalPlansTheNextBatchByWhatTheRefusedOneCarried() async throws {
        // Arrange
        let unit = try await CoreUnitStore.make()
        let kind = UploadKeysKind(device: unit.own, sender: UnreachableServer(), custody: OpenCustody())
        let refusal = UploadKeysAnswer.refused(.code(try ErrorCode("M_INVALID_PARAM")))
        let confirmation = Self.frozen(.confirmCount, body: [:], refusals: 0)
        let withFallback = Self.frozen(.replenish(.asNeeded), body: ["fallback_keys": ["signed_curve25519:AAAAAQ": "key"]], refusals: 2)
        let keysOnly = Self.frozen(.replenish(.asNeeded), body: ["one_time_keys": ["signed_curve25519:AAAAAg": "key"]], refusals: 0)

        // Act
        let results = try await unit.write { txn throws(StoreFailure) in
            [
                try kind.record(.upload, refusal, confirmation, in: &txn), try kind.record(.upload, refusal, withFallback, in: &txn),
                try kind.record(.upload, refusal, keysOnly, in: &txn),
            ].map(Self.plannedNext)
        }

        // Assert
        #expect(
            results == [
                PlannedNext(purpose: .confirmCount, refusals: 1, pause: .seconds(60)),
                PlannedNext(purpose: .replenish(.rotate), refusals: 3, pause: .seconds(240)),
                PlannedNext(purpose: .replenish(.asNeeded), refusals: 1, pause: .seconds(60)),
            ])
    }

    /// The refusal count survives the payload's JSON form, and a payload written without it reads as none.
    @Test func refusalCountRoundTripsAndDefaultsToNone() throws {
        // Arrange
        let counted = UploadKeysPayload(purpose: .replenish(.rotate), stage: .planned, refusals: 4)
        let older: JSONValue = ["stage": "planned", "purpose": "replenish", "fallback": "asNeeded"]

        // Act
        let decoded = try UploadKeysPayload(json: try JSONDocument.parse(counted.jsonValue().encoded()).root)
        let fromOlder = try UploadKeysPayload(json: try JSONDocument.parse(older.encoded()).root)

        // Assert
        #expect(decoded.refusals == 4)
        #expect(decoded.purpose == .replenish(.rotate))
        #expect(fromOlder.refusals == 0)
    }

    /// Creates the account, which queues the first upload.
    static func createAccount(in unit: CoreUnitStore) async throws {
        let keys = KeyMaintenance(creator: unit.creator)
        let own = unit.own
        try await unit.write { txn throws(StoreFailure) in _ = try keys.createAccount(for: own, in: &txn) }
    }

    /// An engine over `unit` on `time`, no jitter.
    static func engine(over unit: CoreUnitStore, on time: ManualTimeSource) throws -> IntentEngine {
        IntentEngine(
            writer: unit.bound.writer, readers: try unit.bound.fixture.readers(), feed: unit.feed, kinds: unit.kinds,
            conditions: AlwaysOnline(), time: time.timeSource, jitter: .none)
    }

    /// The IDs of the keys of `kind` in `state`.
    static func ids(_ kind: PreKeyKind, _ state: PreKeyState, in unit: CoreUnitStore) async throws -> [String] {
        try await unit.read { txn throws(StoreFailure) in try PreKeyStore.keys(kind, state: state, in: txn).map(\.id.text) }
    }

    /// A frozen upload of `purpose` with `body` after `refusals` refusals.
    static func frozen(_ purpose: UploadPurpose, body: JSONValue, refusals: Int) -> UploadKeysPayload {
        UploadKeysPayload(
            purpose: purpose, stage: .frozen(FrozenUpload(batch: IntentID.random(), body: body, output: .noOutboundOutput)), refusals: refusals)
    }

    /// What a record step planned after a refusal; nil for anything else.
    static func plannedNext(_ result: StepResult<UploadKeysStep, UploadKeysPayload>) -> PlannedNext? {
        guard case .nextAfter(.generate, let payload, let pause) = result, case .planned = payload.stage else {
            return nil
        }
        return PlannedNext(purpose: payload.purpose, refusals: payload.refusals, pause: pause)
    }
}

/// The next batch a refusal planned.
struct PlannedNext: Equatable {
    /// Its purpose.
    let purpose: UploadPurpose
    /// The refusals counted so far.
    let refusals: Int
    /// The pause before it.
    let pause: Duration
}

/// The key IDs of one `/keys/upload` body.
struct UploadBody {
    /// The one-time key IDs.
    let oneTimeKeys: [String]
    /// The fallback key IDs.
    let fallbackKeys: [String]
    /// Whether it carries the device keys.
    let hasDeviceKeys: Bool

    /// The IDs of `bytes`, without their algorithm.
    init(_ bytes: [UInt8]) throws {
        let object = try #require(try JSONSerialization.jsonObject(with: Data(bytes)) as? [String: Any])
        oneTimeKeys = Self.ids(object["one_time_keys"])
        fallbackKeys = Self.ids(object["fallback_keys"])
        hasDeviceKeys = object["device_keys"] != nil
    }

    /// The key IDs of one key map, `signed_curve25519:` taken off.
    private static func ids(_ map: Any?) -> [String] {
        ((map as? [String: Any]) ?? [:]).keys.map { $0.replacingOccurrences(of: "signed_curve25519:", with: "") }.sorted()
    }
}

/// A homeserver that refuses the first `refusals` key uploads with 400 `M_INVALID_PARAM` and stores the rest, answering
/// that it holds 50 one-time keys; it records every upload body and refuses everything else.
final class RefusingKeyServer: RequestSender {
    /// The clocks that stamp the answers.
    private let time: TimeSource
    /// Refusals left and the bodies received.
    private let state: Mutex<(refusals: Int, bodies: [[UInt8]])>

    /// A server refusing `refusals` uploads, answering at `time`'s now.
    init(refusals: Int, time: TimeSource) {
        self.time = time
        state = Mutex((refusals, []))
    }

    /// Every upload body, in order.
    var bodies: [[UInt8]] {
        state.withLock { $0.bodies }
    }

    /// Answers `/keys/upload`.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        guard endpoint is FrozenKeysUpload else {
            throw .rejected(.forbidden, status: 403)
        }
        let bytes: [UInt8] =
            switch endpoint.body {
            case .json(let json): json.bytes
            case .form, .none, .file: []
            }
        let refuse = state.withLock { state in
            state.bodies.append(bytes)
            guard state.refusals > 0 else {
                return false
            }
            state.refusals -= 1
            return true
        }
        if refuse {
            throw .rejected(.invalidParam, status: 400)
        }
        let body = Array(#"{"one_time_key_counts":{"signed_curve25519":50}}"#.utf8)
        let value: E.Response
        do throws(ResponseDecodingError) {
            value = try E.decode(HTTPResponse(status: 200, headers: ResponseHeaders(fields: []), body: .memory(body)))
        } catch {
            throw .protocolViolation(error)
        }
        return Received(
            value: value, receivedAt: time.continuousNow, serverDate: .known(ServerInstant(milliseconds: 1_000)),
            trace: RequestTrace(id: options.trace, attempt: 1))
    }

    /// As `send`.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }
}
