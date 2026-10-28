import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Testing

/// Work refused by a locked or suspended account (client-server API "Account locking", "Account suspension"; EI
/// 1.11; backbone 4.3, 5.1; CR-W0-17): the refused intent alone parks `accountRestricted`, and
/// `RestrictedWorkRelease` and `RestrictionProbe` reopen it when the restriction lifts.
///
/// Every wait is an engine handle (`IntentHandle.outcome()`), which resolves when the engine settles or parks the
/// intent, or the probe's own wait on the change feed; nothing polls and nothing reads the wall clock.
///
/// Weaker oracle: the server is the engine tests' `FakeServer`, scripted with the failure the coordinator's
/// classifier gives `M_USER_LOCKED` and `M_USER_SUSPENDED`; the composed app's tests check the same path with the spec's
/// bodies through the production coordinator.
@Suite(.scratchDirectory) struct RestrictedParkTests {
    /// A send refused with the bare `needsUser` class (what the classifier's restriction reaches the engine as) and one
    /// refused with the explicit `accountRestricted` reason both park `accountRestricted`, never
    /// `interactiveAuthRequired`, which would wait for a password prompt that no restriction ever shows.
    @Test func restrictedAccountParksAccountRestricted() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.send, [.failBeforeDelivery(.needsUser), .needUser(.accountRestricted)])
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server)
        let first = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "first", txnId: .generate()))
        let second = newIntent(SendKind.self, SendPayload(room: try TestRooms.s(), body: "second", txnId: .generate()))
        _ = try await harness.insert(first)
        _ = try await harness.insert(second)

        // Act
        let running = harness.startEngine()
        let firstOutcome = await running.engine.handle(for: first.id).outcome()
        let secondOutcome = await running.engine.handle(for: second.id).outcome()
        await running.stop()

        // Assert
        #expect(firstOutcome == .parked(.accountRestricted))
        #expect(secondOutcome == .parked(.accountRestricted))
        #expect(try await harness.owner.header(first.id).parkReason == .known(.accountRestricted))
        #expect(try await harness.owner.header(second.id).parkReason == .known(.accountRestricted))
        #expect(await server.timeline.isEmpty)
    }

    /// A send of a kind that never parks on the user (an automatic or room send) parks `accountRestricted`, a park its
    /// declaration permits: the restriction is not the user's to answer, so `IntentWrites` logs no fault for it, where a
    /// park of such a kind for the user's answer is the undeclared park it logs.
    @Test func restrictedParkOfANeverParkingKindIsPermitted() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.send, [.failBeforeDelivery(.needsUser)])
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server)
        let send = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "refused", txnId: .generate()))
        _ = try await harness.insert(send)

        // Act
        let running = harness.startEngine()
        let outcome = await running.engine.handle(for: send.id).outcome()
        await running.stop()

        // Assert
        #expect(SendKind.userParking == .never)
        #expect(outcome == .parked(.accountRestricted))
        #expect(try await harness.owner.header(send.id).parkReason == .known(.accountRestricted))
        #expect(SendKind.userParking.permission(for: .accountRestricted) == .permitted)
        #expect(SendKind.userParking.permission(for: .interactiveAuthRequired) == .undeclaredUserPark)
    }

    /// The refusal parks only the refused intent: a send into another room, queued while the first is parked, goes
    /// out (a suspended user may still act where the server allows it), and the parked one waits.
    @Test func restrictedParkLeavesOtherLanesRunning() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.send, [.needUser(.accountRestricted)])
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server)
        let refused = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "refused", txnId: .generate()))
        let other = newIntent(SendKind.self, SendPayload(room: try TestRooms.s(), body: "allowed", txnId: .generate()))
        _ = try await harness.insert(refused)
        let running = harness.startEngine()
        let parked = await running.engine.handle(for: refused.id).outcome()

        // Act
        _ = try await harness.insert(other)
        let sent = await running.engine.handle(for: other.id).outcome()
        await running.stop()

        // Assert
        #expect(parked == .parked(.accountRestricted))
        #expect(Self.went(sent))
        #expect(await server.timeline == ["allowed"])
        #expect(try await harness.owner.header(refused.id).parkReason == .known(.accountRestricted))
        #expect(try await harness.owner.header(other.id) == .noRow)
    }

    /// The release reopens every `accountRestricted` park and nothing else: the restricted send goes out with its
    /// transaction ID, and a send parked by the trust policy stays parked.
    @Test func releaseReopensOnlyRestrictedParks() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.send, [.needUser(.accountRestricted)])
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server)
        let restricted = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "restricted", txnId: .generate()))
        let policy = newIntent(PolicyKind.self, RoomPayload(room: try TestRooms.s()))
        _ = try await harness.insert(restricted)
        _ = try await harness.insert(policy)
        let running = harness.startEngine()
        let restrictedPark = await running.engine.handle(for: restricted.id).outcome()
        let policyPark = await running.engine.handle(for: policy.id).outcome()
        let release = RestrictedWorkRelease(kinds: harness.kinds)

        // Act
        let reopened = try await harness.owner.write { txn throws(StoreFailure) in try release.release(in: &txn) }
        let sent = await running.engine.handle(for: restricted.id).outcome()
        await running.stop()

        // Assert
        #expect(restrictedPark == .parked(.accountRestricted))
        #expect(policyPark == .parked(.blockedByPolicy))
        #expect(reopened == [restricted.id])
        #expect(Self.went(sent))
        #expect(await server.timeline == ["restricted"])
        #expect(try await harness.owner.header(policy.id).parkReason == .known(.blockedByPolicy))
        #expect(await server.requests(of: .send).map(\.key) == [restricted.payload.txnId.rawValue, restricted.payload.txnId.rawValue])
    }

    /// A probe refused again reopens only the oldest restricted park: one more request reaches the server, the probe
    /// parks `accountRestricted` again, and the younger park is not touched.
    @Test func probeRefusedAgainTouchesOnlyTheOldestPark() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let server = FakeServer()
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server)
        let parked = try await Self.parkTwo(harness: harness, server: server)
        let older = parked.older
        let younger = parked.younger
        await server.script(.send, [.needUser(.accountRestricted)])
        let probe = Self.probe(harness)
        let running = harness.startEngine()

        // Act
        let outcome = try await probe.probe()
        await running.stop()

        // Assert
        #expect(outcome == .refused(older.id))
        #expect(await server.requests(of: .send).count == 3)
        #expect(await server.requests(of: .send).last?.key == older.payload.txnId.rawValue)
        #expect(try await harness.owner.header(older.id).parkReason == .known(.accountRestricted))
        #expect(try await harness.owner.header(younger.id).parkReason == .known(.accountRestricted))
    }

    /// A probe the server lets through releases every other restricted park: both sends go out once each with their
    /// own transaction IDs.
    @Test func probeThatGoesThroughReleasesEveryRestrictedPark() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let server = FakeServer()
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server)
        let parked = try await Self.parkTwo(harness: harness, server: server)
        let older = parked.older
        let younger = parked.younger
        let probe = Self.probe(harness)
        let running = harness.startEngine()

        // Act
        let outcome = try await probe.probe()
        let olderSent = await running.engine.handle(for: older.id).outcome()
        let youngerSent = await running.engine.handle(for: younger.id).outcome()
        await running.stop()

        // Assert
        #expect(outcome == .lifted(probe: older.id, released: [younger.id]))
        #expect(Self.went(olderSent))
        #expect(Self.went(youngerSent))
        #expect(await server.timeline.count == 2)
        #expect(await server.events[older.payload.txnId.rawValue] == "older")
        #expect(await server.events[younger.payload.txnId.rawValue] == "younger")
        #expect(try await harness.owner.header(older.id) == .noRow)
        #expect(try await harness.owner.header(younger.id) == .noRow)
    }

    /// With nothing parked `accountRestricted` a probe writes nothing and sends nothing.
    @Test func probeWithNothingParkedSendsNothing() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let server = FakeServer()
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server)
        let policy = newIntent(PolicyKind.self, RoomPayload(room: try TestRooms.s()))
        _ = try await harness.insert(policy)
        let running = harness.startEngine()
        let parked = await running.engine.handle(for: policy.id).outcome()

        // Act
        let outcome = try await Self.probe(harness).probe()
        await running.stop()

        // Assert
        #expect(parked == .parked(.blockedByPolicy))
        #expect(outcome == .nothingParked)
        #expect(await server.requests.isEmpty)
        #expect(try await harness.owner.header(policy.id).parkReason == .known(.blockedByPolicy))
    }

    /// Two sends in rooms R and S, inserted in that order, both parked `accountRestricted` by the server, with the
    /// engine stopped again; each wait is the engine's handle, which resolves when the intent parks.
    private static func parkTwo(harness: EngineHarness, server: FakeServer) async throws -> ParkedSends {
        await server.script(.send, [.needUser(.accountRestricted), .needUser(.accountRestricted)])
        let older = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "older", txnId: .generate()))
        let younger = newIntent(SendKind.self, SendPayload(room: try TestRooms.s(), body: "younger", txnId: .generate()))
        _ = try await harness.insert(older)
        _ = try await harness.insert(younger)
        let running = harness.startEngine()
        let olderPark = await running.engine.handle(for: older.id).outcome()
        let youngerPark = await running.engine.handle(for: younger.id).outcome()
        await running.stop()
        #expect(olderPark == .parked(.accountRestricted))
        #expect(youngerPark == .parked(.accountRestricted))
        return ParkedSends(older: older, younger: younger)
    }

    /// Whether a handle's outcome says the intent went through: it succeeded while the handle waited, or its row was
    /// already gone when the handle asked (a succeeded send's row is deleted in its recording transaction).
    private static func went(_ outcome: IntentOutcome) -> Bool {
        outcome == .succeeded || outcome == .removed
    }

    /// A probe over the harness's owner.
    private static func probe(_ harness: EngineHarness) -> RestrictionProbe {
        RestrictionProbe(
            writer: harness.owner.writer, readers: harness.owner.readers, feed: harness.owner.feed, kinds: harness.kinds, context: .withoutAttention,
            time: harness.time)
    }
}

/// Two sends parked `accountRestricted`, in their creation order.
private struct ParkedSends {
    /// The one created first, which a probe reopens.
    let older: NewIntent<SendKind>
    /// The one created second.
    let younger: NewIntent<SendKind>
}
