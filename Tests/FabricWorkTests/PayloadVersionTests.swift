import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// Intent rows written by a newer build (backbone 4.2, attack R3-INTEGRITY-10; BB-A30 intent variant, unit).
@Suite(.scratchDirectory) struct PayloadVersionTests {
    /// An older owner neither runs nor writes an intent whose payload version it does not know: its attempt
    /// count, step and version stay as the newer build wrote them, the room's lane waits behind it, an intent
    /// depending on it waits, other lanes proceed, and a cancel is refused, all read once the older engine is
    /// quiescent. The newer owner then sends it once, before what waited for it.
    @Test func unknownIntentPayloadVersionIsNeitherRunNorWritten() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        let time = ManualTimeSource()
        let roomR = try TestRooms.r()
        let roomS = try TestRooms.s()
        let roomT = try RoomId("!t:example.org")
        var newerKinds = IntentKindRegistry()
        try newerKinds.register(VersionedKindV3(server: server))
        try newerKinds.register(SendKind(server: server))
        let older = try EngineHarness(owner: try await fixture.owner(), server: server, time: time.timeSource)
        let gated = newIntent(
            VersionedKindV3.self, VersionedPayloadV3(room: roomR, text: "gated", priority: 1, channel: "secure"))
        let behind = newIntent(SendKind.self, SendPayload(room: roomR, body: "behind", txnId: .generate()))
        let dependent = newIntent(
            SendKind.self, SendPayload(room: roomT, body: "dependent", txnId: .generate()),
            dependencies: [IntentDependency(target: gated.id, kind: .mustSucceedFirst)])
        let other = newIntent(SendKind.self, SendPayload(room: roomS, body: "other room", txnId: .generate()))
        let newerCreator = IntentCreator(kinds: newerKinds)
        _ = try await older.owner.write { txn throws(StoreFailure) in try newerCreator.insert(gated, in: &txn) }
        for send in [behind, dependent, other] {
            _ = try await older.insert(send)
        }
        let before = try await older.owner.header(gated.id)

        // Act
        let olderEngine = older.engine()
        _ = try await olderEngine.runUntilQuiescent()
        let timelineAfterOlder = await server.timeline
        let cancel = try await olderEngine.cancel(gated.id)
        await time.settle()
        await olderEngine.stop()
        let afterOlder = try await older.owner.header(gated.id)
        let behindAfterOlder = try await older.owner.header(behind.id)
        let dependentAfterOlder = try await older.owner.header(dependent.id)
        await older.owner.release()
        let newer = EngineHarness(
            owner: try await fixture.owner(role: .host), kinds: newerKinds, conditions: TestConditions(), time: time.timeSource)
        let newerEngine = newer.engine()
        _ = try await newerEngine.runUntilQuiescent()
        let rowsAfterNewer = try await newer.owner.allIntents()
        await newerEngine.stop()

        // Assert
        #expect(timelineAfterOlder == ["other room"])
        #expect(afterOlder == before)
        #expect(afterOlder.payloadVersion == 3)
        #expect(cancel == .notThisBuild)
        #expect(behindAfterOlder.step == SendStep.compose.rawValue)
        #expect(dependentAfterOlder.step == SendStep.compose.rawValue)
        let timeline = await server.timeline
        #expect(Array(timeline.prefix(2)) == ["other room", "gated sent by version 3 on secure"])
        #expect(Set(timeline.dropFirst(2)) == ["behind", "dependent"])
        #expect(await server.requests(of: .send).filter { $0.key == "gated" }.count == 1)
        #expect(timeline.count == 4)
        #expect(rowsAfterNewer.isEmpty)
    }
}

/// Fixtures of every released kind and payload version decode in this build (backbone 4.2, DC 5.6; attack
/// R3-INTEGRITY-10). Later packages add the fixtures of their kinds to `IntentFixtures.released`.
struct IntentFixtureTests {
    /// Each released payload decodes, through the registry's versioned decoder, to the payload it was
    /// written from.
    @Test(arguments: IntentFixtures.released)
    func releasedPayloadDecodesAtItsVersion(_ fixture: IntentFixture) throws {
        // Arrange
        let kinds = try TestRegistry.kinds(server: FakeServer())

        // Act
        let decoded = kinds.decodeFixture(
            kind: fixture.kind, version: try PayloadVersion(fixture.version), payload: Array(fixture.json.utf8))

        // Assert
        guard case .decoded(let payload) = decoded else {
            Issue.record("fixture \(fixture.kind) v\(fixture.version) did not decode: \(decoded)")
            return
        }
        #expect(fixture.matches(payload))
    }

    /// A payload version newer than the build writes is refused rather than decoded as something else.
    @Test func payloadVersionNewerThanTheBuildIsRefused() throws {
        // Arrange
        let kinds = try TestRegistry.kinds(server: FakeServer())
        let json = #"{"room":"!r:example.org","text":"gated","priority":1,"channel":"secure"}"#

        // Act
        let decoded = kinds.decodeFixture(kind: VersionedKind.id, version: try PayloadVersion(3), payload: Array(json.utf8))

        // Assert
        guard case .unknownVersion = decoded else {
            Issue.record("a version 3 payload was not refused: \(decoded)")
            return
        }
    }
}

/// One released payload of one kind and version, with the value it must decode to.
struct IntentFixture: Sendable, CustomTestStringConvertible {
    /// The kind.
    let kind: IntentKindID
    /// The payload version.
    let version: Int64
    /// The stored payload JSON.
    let json: String
    /// Whether a decoded payload is the expected one.
    let matches: @Sendable (any IntentPayload) -> Bool

    /// `kind vN`.
    var testDescription: String { "\(kind) v\(version)" }
}

/// The released payloads of the test kinds.
enum IntentFixtures {
    /// Every fixture.
    static let released: [IntentFixture] = [
        IntentFixture(
            kind: VersionedKind.id, version: 1, json: #"{"room":"!r:example.org","text":"hello"}"#,
            matches: { ($0 as? VersionedPayload).map { $0.room.rawValue == "!r:example.org" && $0.text == "hello" && $0.priority == 0 } ?? false }),
        IntentFixture(
            kind: VersionedKind.id, version: 2, json: #"{"room":"!r:example.org","text":"hello","priority":7}"#,
            matches: { ($0 as? VersionedPayload).map { $0.text == "hello" && $0.priority == 7 } ?? false }),
        IntentFixture(
            kind: SendKind.id, version: 1,
            json: #"{"room":"!r:example.org","body":"hi","txnId":"fabAAAAAAAAAAAAAAAAAAAAAA","frozen":"hi"}"#,
            matches: { ($0 as? SendPayload).map { $0.body == "hi" && $0.request == .bytes("hi") } ?? false }),
    ]
}
