import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// Work refused by a locked or suspended account (client-server API "Account locking", "Account suspension"; EI
/// 1.11; backbone 4.3, 5.1; CR-W0-17): the refused intent alone parks `accountRestricted`, and
/// `RestrictedWorkRelease` and `RestrictionProbe` reopen it when the restriction lifts.
///
/// Every engine runs on a manual clock and is read once quiescent; a park is read from a watch registered before the
/// engine starts (`IntentEngine.watch(_:)`), and the probe waits on the change feed. Nothing polls and nothing reads the
/// wall clock.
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
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.send, [.failBeforeDelivery(.needsUser), .needUser(.accountRestricted)])
        let time = ManualTimeSource()
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server, time: time.timeSource)
        let first = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "first", txnId: .generate()))
        let second = newIntent(SendKind.self, SendPayload(room: try TestRooms.s(), body: "second", txnId: .generate()))
        _ = try await harness.insert(first)
        _ = try await harness.insert(second)

        let engine = harness.engine()
        let firstWatch = await engine.watch(first.id)
        let secondWatch = await engine.watch(second.id)

        // Act
        _ = try await engine.runUntilQuiescent()
        let firstOutcome = firstWatch.settled
        let secondOutcome = secondWatch.settled
        await engine.stop()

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
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.send, [.failBeforeDelivery(.needsUser)])
        let time = ManualTimeSource()
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server, time: time.timeSource)
        let send = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "refused", txnId: .generate()))
        _ = try await harness.insert(send)

        let engine = harness.engine()
        let watch = await engine.watch(send.id)

        // Act
        _ = try await engine.runUntilQuiescent()
        let outcome = watch.settled
        await engine.stop()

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
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.send, [.needUser(.accountRestricted)])
        let time = ManualTimeSource()
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server, time: time.timeSource)
        let refused = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "refused", txnId: .generate()))
        let other = newIntent(SendKind.self, SendPayload(room: try TestRooms.s(), body: "allowed", txnId: .generate()))
        _ = try await harness.insert(refused)
        let engine = harness.engine()
        let refusedWatch = await engine.watch(refused.id)
        let otherWatch = await engine.watch(other.id)
        _ = try await engine.runUntilQuiescent()
        let parked = refusedWatch.settled

        // Act
        _ = try await harness.insert(other)
        await time.settle()
        let sent = otherWatch.settled
        await engine.stop()

        // Assert
        #expect(parked == .parked(.accountRestricted))
        #expect(sent == .succeeded)
        #expect(await server.timeline == ["allowed"])
        #expect(try await harness.owner.header(refused.id).parkReason == .known(.accountRestricted))
        #expect(try await harness.owner.header(other.id) == .noRow)
    }

    /// The release reopens every `accountRestricted` park and nothing else: the restricted send goes out with its
    /// transaction ID, and a send parked by the trust policy stays parked.
    @Test func releaseReopensOnlyRestrictedParks() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.send, [.needUser(.accountRestricted)])
        let time = ManualTimeSource()
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server, time: time.timeSource)
        let restricted = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "restricted", txnId: .generate()))
        let policy = newIntent(PolicyKind.self, RoomPayload(room: try TestRooms.s()))
        _ = try await harness.insert(restricted)
        _ = try await harness.insert(policy)
        let engine = harness.engine()
        let restrictedWatch = await engine.watch(restricted.id)
        let policyWatch = await engine.watch(policy.id)
        _ = try await engine.runUntilQuiescent()
        let restrictedPark = restrictedWatch.settled
        let policyPark = policyWatch.settled
        let release = RestrictedWorkRelease(kinds: harness.kinds)

        // Act
        let reopened = try await harness.owner.write { txn throws(StoreFailure) in try release.release(in: &txn) }
        await time.settle()
        let restrictedRow = try await harness.owner.header(restricted.id)
        await engine.stop()

        // Assert
        #expect(restrictedPark == .parked(.accountRestricted))
        #expect(policyPark == .parked(.blockedByPolicy))
        #expect(reopened == [restricted.id])
        #expect(restrictedRow == .noRow)
        #expect(await server.timeline == ["restricted"])
        #expect(try await harness.owner.header(policy.id).parkReason == .known(.blockedByPolicy))
        #expect(await server.requests(of: .send).map(\.key) == [restricted.payload.txnId.rawValue, restricted.payload.txnId.rawValue])
    }

    /// A probe refused again reopens only the oldest restricted park: one more request reaches the server, the probe
    /// parks `accountRestricted` again, and the younger park is not touched.
    @Test func probeRefusedAgainTouchesOnlyTheOldestPark() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        let time = ManualTimeSource()
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server, time: time.timeSource)
        let parked = try await Self.parkTwo(harness: harness, server: server)
        let older = parked.older
        let younger = parked.younger
        await server.script(.send, [.needUser(.accountRestricted)])
        let probe = Self.probe(harness)
        let engine = harness.engine()
        _ = try await engine.runUntilQuiescent()

        // Act
        let outcome = try await probe.probe()
        await time.settle()
        await engine.stop()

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
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        let time = ManualTimeSource()
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server, time: time.timeSource)
        let parked = try await Self.parkTwo(harness: harness, server: server)
        let older = parked.older
        let younger = parked.younger
        let probe = Self.probe(harness)
        let engine = harness.engine()
        _ = try await engine.runUntilQuiescent()

        // Act
        let outcome = try await probe.probe()
        await time.settle()
        await engine.stop()

        // Assert
        #expect(outcome == .lifted(probe: older.id, released: [younger.id]))
        #expect(await server.timeline.count == 2)
        #expect(await server.requests(of: .send).count == 4)
        #expect(await server.events[older.payload.txnId.rawValue] == "older")
        #expect(await server.events[younger.payload.txnId.rawValue] == "younger")
        #expect(try await harness.owner.header(older.id) == .noRow)
        #expect(try await harness.owner.header(younger.id) == .noRow)
    }

    /// With nothing parked `accountRestricted` a probe writes nothing and sends nothing.
    @Test func probeWithNothingParkedSendsNothing() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        let time = ManualTimeSource()
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server, time: time.timeSource)
        let policy = newIntent(PolicyKind.self, RoomPayload(room: try TestRooms.s()))
        _ = try await harness.insert(policy)
        let engine = harness.engine()
        let watch = await engine.watch(policy.id)
        _ = try await engine.runUntilQuiescent()
        let parked = watch.settled

        // Act
        let outcome = try await Self.probe(harness).probe()
        await time.settle()
        await engine.stop()

        // Assert
        #expect(parked == .parked(.blockedByPolicy))
        #expect(outcome == .nothingParked)
        #expect(await server.requests.isEmpty)
        #expect(try await harness.owner.header(policy.id).parkReason == .known(.blockedByPolicy))
    }

    /// Two sends in rooms R and S, inserted in that order, both parked `accountRestricted` by the server, with the
    /// engine stopped again; each park is read from a watch registered before the engine started.
    private static func parkTwo(harness: EngineHarness, server: FakeServer) async throws -> ParkedSends {
        await server.script(.send, [.needUser(.accountRestricted), .needUser(.accountRestricted)])
        let older = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "older", txnId: .generate()))
        let younger = newIntent(SendKind.self, SendPayload(room: try TestRooms.s(), body: "younger", txnId: .generate()))
        _ = try await harness.insert(older)
        _ = try await harness.insert(younger)
        let engine = harness.engine()
        let olderWatch = await engine.watch(older.id)
        let youngerWatch = await engine.watch(younger.id)
        _ = try await engine.runUntilQuiescent()
        let olderPark = olderWatch.settled
        let youngerPark = youngerWatch.settled
        await engine.stop()
        #expect(olderPark == .parked(.accountRestricted))
        #expect(youngerPark == .parked(.accountRestricted))
        return ParkedSends(older: older, younger: younger)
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
