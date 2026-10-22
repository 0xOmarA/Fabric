import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// Work refused by a locked or suspended account (client-server API "Account locking", "Account suspension"; EI
/// 1.11; backbone 4.3, 5.1; CR-W0-17): the refused intent alone parks `accountRestricted`, and
/// `RestrictedWorkRelease` and `RestrictionProbe` reopen it when the restriction lifts.
///
/// Weaker oracle: the server is the engine tests' `FakeServer`, scripted with the failure the coordinator's
/// classifier gives `M_USER_LOCKED` and `M_USER_SUSPENDED`; the runtime's tests check the same path against tuwunel
/// behind the fault proxy.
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
        try await eventually("both sends parked") {
            let firstState = try await harness.owner.header(first.id).state
            let secondState = try await harness.owner.header(second.id).state
            return firstState == .parked && secondState == .parked
        }
        await running.stop()

        // Assert
        #expect(try await harness.owner.header(first.id).parkReason == .known(.accountRestricted))
        #expect(try await harness.owner.header(second.id).parkReason == .known(.accountRestricted))
        #expect(await server.timeline.isEmpty)
    }

    /// A send of a kind that never parks on the user (an automatic or room send) parks `accountRestricted` without the
    /// fault `IntentWrites` logs for a kind parking on the user: the restriction is not the user's to answer.
    @Test func restrictedParkOfANeverParkingKindLogsNoFault() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.send, [.failBeforeDelivery(.needsUser)])
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server)
        let send = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "refused", txnId: .generate()))
        _ = try await harness.insert(send)
        let start = Date.now.addingTimeInterval(-1)

        // Act
        let running = harness.startEngine()
        try await eventually("the send parked") { try await harness.owner.header(send.id).state == .parked }
        await running.stop()
        let faults = try FaultLog.faults(on: .intents, since: start).filter { $0.contains(send.id.description) }

        // Assert
        #expect(SendKind.userParking == .never)
        #expect(try await harness.owner.header(send.id).parkReason == .known(.accountRestricted))
        #expect(faults.isEmpty, "faults: \(faults)")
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
        try await eventually("the first send parked") { try await harness.owner.header(refused.id).state == .parked }

        // Act
        _ = try await harness.insert(other)
        try await eventually("the other room's send went out") { await server.timeline == ["allowed"] }
        await running.stop()

        // Assert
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
        try await eventually("both parked") {
            let restrictedState = try await harness.owner.header(restricted.id).state
            let policyState = try await harness.owner.header(policy.id).state
            return restrictedState == .parked && policyState == .parked
        }
        let release = RestrictedWorkRelease(kinds: harness.kinds)

        // Act
        let reopened = try await harness.owner.write { txn throws(StoreFailure) in try release.release(in: &txn) }
        try await eventually("the restricted send went out") { await server.timeline == ["restricted"] }
        await running.stop()

        // Assert
        #expect(reopened == [restricted.id])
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
        try await eventually("both sends went out") { await server.timeline.count == 2 }
        await running.stop()

        // Assert
        #expect(outcome == .lifted(probe: older.id, released: [younger.id]))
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
        try await eventually("the policy park") { try await harness.owner.header(policy.id).state == .parked }

        // Act
        let outcome = try await Self.probe(harness).probe()
        await running.stop()

        // Assert
        #expect(outcome == .nothingParked)
        #expect(await server.requests.isEmpty)
        #expect(try await harness.owner.header(policy.id).parkReason == .known(.blockedByPolicy))
    }

    /// Two sends in rooms R and S, inserted in that order, both parked `accountRestricted` by the server, with the
    /// engine stopped again.
    private static func parkTwo(harness: EngineHarness, server: FakeServer) async throws -> ParkedSends {
        await server.script(.send, [.needUser(.accountRestricted), .needUser(.accountRestricted)])
        let older = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "older", txnId: .generate()))
        let younger = newIntent(SendKind.self, SendPayload(room: try TestRooms.s(), body: "younger", txnId: .generate()))
        _ = try await harness.insert(older)
        _ = try await harness.insert(younger)
        let running = harness.startEngine()
        try await eventually("both sends parked") {
            let olderState = try await harness.owner.header(older.id).state
            let youngerState = try await harness.owner.header(younger.id).state
            return olderState == .parked && youngerState == .parked
        }
        await running.stop()
        return ParkedSends(older: older, younger: younger)
    }

    /// A probe over the harness's owner.
    private static func probe(_ harness: EngineHarness) -> RestrictionProbe {
        RestrictionProbe(
            writer: harness.owner.writer, readers: harness.owner.readers, feed: harness.owner.feed, kinds: harness.kinds, context: .withoutAttention)
    }
}

/// Two sends parked `accountRestricted`, in their creation order.
private struct ParkedSends {
    /// The one created first, which a probe reopens.
    let older: NewIntent<SendKind>
    /// The one created second.
    let younger: NewIntent<SendKind>
}
