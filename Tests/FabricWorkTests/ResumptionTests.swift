import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// Where interrupted remote steps resume (backbone 4.3 `Resumption`, 4.4; attacks R1-IC-07, R2-INTEGRITY-10;
/// C32 engine part).
@Suite(.scratchDirectory) struct ResumptionTests {
    /// A shared-document PUT whose response was lost is never resent after a restart: the next owner rebases
    /// from `fetchLatest`, finds its patch already in the latest copy (which another device has edited since)
    /// and succeeds without a second PUT, so the other device's entry survives.
    @Test func rebaseKindNeverResendsAfterRestart() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.putDocument, [.deliverAndDropResponse])
        let clock = ManualClock()
        let edit = newIntent(DocumentKind.self, DocumentPayload(patch: "X"))
        let first = try EngineHarness(owner: try await fixture.owner(), server: server, time: .manual(clock))
        _ = try await first.insert(edit)
        let firstRun = first.startEngine()
        try await eventually("the lost PUT recorded") { try await first.owner.header(edit.id).attempts == 1 }
        await firstRun.stop()
        await first.owner.release()
        await server.editDocument("base,X,Y")
        let second = try EngineHarness(owner: try await fixture.owner(role: .host), server: server, time: .manual(clock))

        // Act
        let secondRun = second.startEngine()
        try await eventually("the edit settles") { try await second.owner.header(edit.id) == .noRow }
        await secondRun.stop()

        // Assert
        #expect(await server.requests(of: .putDocument).map(\.body) == ["base,X"])
        #expect(await server.requests(of: .fetchDocument).count == 2)
        #expect(await server.document == "base,X,Y")
    }

    /// A room creation whose response was lost is read back before anything is sent again by the next owner:
    /// the room exists, so the intent succeeds with one `createRoom` request and one room (backbone 4.4, 4.5:
    /// outcome unknown with `requiresVerification` verifies first, after a restart or handover too).
    @Test func createRoomWithLostResponseIsReadBackBeforeAnyResendAfterHandover() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.createRoom, [.deliverAndDropResponse])
        let clock = ManualClock()
        let create = newIntent(CreateRoomKind.self, KeyPayload(key: "dm"))
        let first = try EngineHarness(owner: try await fixture.owner(), server: server, time: .manual(clock))
        _ = try await first.insert(create)
        let firstRun = first.startEngine()
        try await eventually("the lost response recorded") { try await first.owner.header(create.id).attempts == 1 }
        await firstRun.stop()
        await first.owner.release()
        let second = try EngineHarness(owner: try await fixture.owner(role: .host), server: server, time: .manual(clock))

        // Act
        let secondRun = second.startEngine()
        try await eventually("the creation settles") { try await second.owner.header(create.id) == .noRow }
        await secondRun.stop()

        // Assert
        #expect(await server.rooms == ["dm"])
        #expect(await server.requests(of: .createRoom).count == 1)
        #expect(await server.requests.map(\.operation) == [.findRoom, .createRoom, .findRoom])
    }

    /// A kind whose write resumes from its check step re-runs the check after a lost response: another device
    /// changed the value meanwhile, so the check fails and the write is never sent again (attack
    /// R2-INTEGRITY-10).
    @Test func rebaseToCheckStepRerunsTheCheckAfterLostResponse() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.write, [.deliverAndDropResponse])
        let clock = ManualClock()
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server, time: .manual(clock))
        let write = newIntent(CheckedWriteKind.self, CheckedPayload(expected: "A", newValue: "B"))
        _ = try await harness.insert(write)
        let running = harness.startEngine()
        try await eventually("the write rebased to its check after the lost response") {
            let row = try await harness.owner.header(write.id)
            return row.step == CheckedStep.check.rawValue && row.attempts == 1 && clock.sleeperCount == 1
        }
        await server.setCheckedValue("Z")

        // Act
        await clock.advance(by: .seconds(2))
        try await eventually("the intent fails its check") { try await harness.owner.header(write.id).state == .failed }
        await running.stop()

        // Assert
        #expect(await server.requests.map(\.operation) == [.check, .write, .check])
        let failed = try await harness.owner.header(write.id)
        #expect(failed.terminalReason == .known(.rejected(try ErrorCode("M_CONFLICT"))))
        #expect(await server.checkedValue == "Z")
    }

    /// The transaction recording a delivered PUT fails with transient storage trouble: the local retry rebases
    /// from `fetchLatest` instead of resending the merged bytes, finds its patch in the latest copy (which
    /// another device has edited since) and succeeds without a second PUT (attacks R1-IC-07,
    /// R2-INTEGRITY-10).
    @Test func storageTroubleAfterADeliveredPutRebasesInsteadOfResending() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let server = FakeServer()
        let faults = StoreFaults([.busy])
        let clock = ManualClock()
        var kinds = IntentKindRegistry()
        try kinds.register(DocumentKind(server: server, putRecordFaults: faults))
        let harness = EngineHarness(
            owner: try await fixture.owner(), kinds: kinds, conditions: TestConditions(), time: .manual(clock))
        let edit = newIntent(DocumentKind.self, DocumentPayload(patch: "X"))
        _ = try await harness.insert(edit)
        let running = harness.startEngine()
        try await eventually("the recording of the delivered PUT failed") {
            await server.requests(of: .putDocument).count == 1 && faults.remaining.isEmpty && clock.sleeperCount == 1
        }
        let rowAfterTrouble = try await harness.owner.header(edit.id)
        await server.editDocument("base,X,Y")

        // Act
        await clock.advance(by: .seconds(60))
        try await eventually("the edit settles") { try await harness.owner.header(edit.id) == .noRow }
        await running.stop()

        // Assert
        #expect(rowAfterTrouble.step == DocumentStep.put.rawValue)
        #expect(rowAfterTrouble.state == .pending)
        #expect(await server.requests(of: .putDocument).map(\.body) == ["base,X"])
        #expect(await server.requests(of: .fetchDocument).count == 2)
        #expect(await server.document == "base,X,Y")
    }

    /// A PUT the server refuses for the account ("needs the user" without a reason: a lock or suspension,
    /// CR-W0-17) parks `accountRestricted` at its step; reopened by the user in the same process, it rebases from
    /// `fetchLatest` and PUTs bytes merged against the latest copy, never the parked bytes, so another device's edit
    /// made while it was parked survives (attack R1-IC-07).
    @Test func putParkedAfterItsRequestRebasesWhenReopened() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.putDocument, [.failBeforeDelivery(.needsUser)])
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server)
        let edit = newIntent(DocumentKind.self, DocumentPayload(patch: "X"))
        _ = try await harness.insert(edit)
        let running = harness.startEngine()
        try await eventually("the PUT parked") { try await harness.owner.header(edit.id).state == .parked }
        let parked = try await harness.owner.header(edit.id)
        await server.editDocument("base,Y")

        // Act
        let reopened = try await running.engine.reopen(edit.id)
        try await eventually("the edit settles") { try await harness.owner.header(edit.id) == .noRow }
        await running.stop()

        // Assert
        #expect(parked.step == DocumentStep.put.rawValue)
        #expect(parked.parkReason == .known(.accountRestricted))
        #expect(reopened == .reopened)
        #expect(await server.requests(of: .putDocument).map(\.body) == ["base,X", "base,Y,X"])
        #expect(await server.requests(of: .fetchDocument).count == 2)
        #expect(await server.document == "base,Y,X")
    }

    /// Three sends queued offline survive their owner's end: the next owner sends all three once, in queue
    /// order, with their original transaction IDs (C32 engine part).
    @Test func offlineSendsSurviveOwnerChangeInOrderWithTheirTransactionIds() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let server = FakeServer()
        let room = try TestRooms.r()
        let sends = (1...3).map { newIntent(SendKind.self, SendPayload(room: room, body: "message \($0)", txnId: .generate())) }
        let offline = try EngineHarness(
            owner: try await fixture.owner(), server: server, conditions: TestConditions(path: .unsatisfied))
        for send in sends {
            _ = try await offline.insert(send)
        }
        let offlineRun = offline.startEngine()
        try await eventually("the head composed") {
            try await offline.owner.header(sends[0].id).step == SendStep.freeze.rawValue
        }
        await offlineRun.stop()
        await offline.owner.release()
        let online = try EngineHarness(owner: try await fixture.owner(role: .host), server: server)

        // Act
        let onlineRun = online.startEngine()
        try await eventually("three sends delivered") { await server.timeline.count == 3 }
        await onlineRun.stop()

        // Assert
        #expect(await server.timeline == ["message 1", "message 2", "message 3"])
        #expect(await server.requests(of: .send).map(\.key) == sends.map(\.payload.txnId.rawValue))
    }
}
