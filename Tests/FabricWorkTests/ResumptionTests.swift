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
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.putDocument, [.deliverAndDropResponse])
        let time = ManualTimeSource()
        let edit = newIntent(DocumentKind.self, DocumentPayload(patch: "X"))
        let first = try EngineHarness(owner: try await fixture.owner(), server: server, time: time.timeSource)
        _ = try await first.insert(edit)
        let firstEngine = first.engine()
        _ = try await firstEngine.runUntilQuiescent()
        let attemptsAfterTheLostPut = try await first.owner.header(edit.id).attempts
        await firstEngine.stop()
        await first.owner.release()
        await server.editDocument("base,X,Y")
        let second = try EngineHarness(owner: try await fixture.owner(role: .host), server: server, time: time.timeSource)
        let secondEngine = second.engine()

        // Act
        _ = try await secondEngine.runUntilQuiescent()
        let row = try await second.owner.header(edit.id)
        await secondEngine.stop()

        // Assert
        #expect(attemptsAfterTheLostPut == 1)
        #expect(row == .noRow)
        #expect(await server.requests(of: .putDocument).map(\.body) == ["base,X"])
        #expect(await server.requests(of: .fetchDocument).count == 2)
        #expect(await server.document == "base,X,Y")
    }

    /// A room creation whose response was lost is read back before anything is sent again by the next owner:
    /// the room exists, so the intent succeeds with one `createRoom` request and one room (backbone 4.4, 4.5:
    /// outcome unknown with `requiresVerification` verifies first, after a restart or handover too).
    @Test func createRoomWithLostResponseIsReadBackBeforeAnyResendAfterHandover() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.createRoom, [.deliverAndDropResponse])
        let time = ManualTimeSource()
        let create = newIntent(CreateRoomKind.self, KeyPayload(key: "dm"))
        let first = try EngineHarness(owner: try await fixture.owner(), server: server, time: time.timeSource)
        _ = try await first.insert(create)
        let firstEngine = first.engine()
        _ = try await firstEngine.runUntilQuiescent()
        let attemptsAfterTheLostResponse = try await first.owner.header(create.id).attempts
        await firstEngine.stop()
        await first.owner.release()
        let second = try EngineHarness(owner: try await fixture.owner(role: .host), server: server, time: time.timeSource)
        let secondEngine = second.engine()

        // Act
        _ = try await secondEngine.runUntilQuiescent()
        let row = try await second.owner.header(create.id)
        await secondEngine.stop()

        // Assert
        #expect(attemptsAfterTheLostResponse == 1)
        #expect(row == .noRow)
        #expect(await server.rooms == ["dm"])
        #expect(await server.requests(of: .createRoom).count == 1)
        #expect(await server.requests.map(\.operation) == [.findRoom, .createRoom, .findRoom])
    }

    /// A kind whose write resumes from its check step re-runs the check after a lost response: another device
    /// changed the value meanwhile, so the check fails and the write is never sent again (attack
    /// R2-INTEGRITY-10).
    @Test func rebaseToCheckStepRerunsTheCheckAfterLostResponse() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.write, [.deliverAndDropResponse])
        let time = ManualTimeSource()
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server, time: time.timeSource)
        let write = newIntent(CheckedWriteKind.self, CheckedPayload(expected: "A", newValue: "B"))
        _ = try await harness.insert(write)
        let engine = harness.engine()
        _ = try await engine.runUntilQuiescent()
        let rebased = try await harness.owner.header(write.id)
        let sleepersAfterTheLostResponse = time.sleeperCount
        await server.setCheckedValue("Z")

        // Act
        await time.advance(by: RetryPolicy.backoff(profile: CheckedWriteKind.profile, attempt: .first, jitter: .none))
        let state = try await harness.owner.header(write.id).state
        await engine.stop()

        // Assert
        #expect(rebased.step == CheckedStep.check.rawValue)
        #expect(rebased.attempts == 1)
        #expect(sleepersAfterTheLostResponse == 1)
        #expect(state == .failed)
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
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        let faults = StoreFaults([.busy])
        let time = ManualTimeSource()
        var kinds = IntentKindRegistry()
        try kinds.register(DocumentKind(server: server, putRecordFaults: faults))
        let harness = EngineHarness(
            owner: try await fixture.owner(), kinds: kinds, conditions: TestConditions(), time: time.timeSource)
        let edit = newIntent(DocumentKind.self, DocumentPayload(patch: "X"))
        _ = try await harness.insert(edit)
        let engine = harness.engine()
        _ = try await engine.runUntilQuiescent()
        let putsAfterTrouble = await server.requests(of: .putDocument).count
        let faultsLeft = faults.remaining
        let sleepersAfterTrouble = time.sleeperCount
        let rowAfterTrouble = try await harness.owner.header(edit.id)
        await server.editDocument("base,X,Y")

        // Act
        await time.advance(by: .seconds(60))
        let row = try await harness.owner.header(edit.id)
        await engine.stop()

        // Assert
        #expect(putsAfterTrouble == 1)
        #expect(faultsLeft.isEmpty)
        #expect(sleepersAfterTrouble == 1)
        #expect(row == .noRow)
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
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.putDocument, [.failBeforeDelivery(.needsUser)])
        let time = ManualTimeSource()
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server, time: time.timeSource)
        let edit = newIntent(DocumentKind.self, DocumentPayload(patch: "X"))
        _ = try await harness.insert(edit)
        let engine = harness.engine()
        _ = try await engine.runUntilQuiescent()
        let parked = try await harness.owner.header(edit.id)
        await server.editDocument("base,Y")

        // Act
        let reopened = try await engine.reopen(edit.id)
        await time.settle()
        let row = try await harness.owner.header(edit.id)
        await engine.stop()

        // Assert
        #expect(parked.state == .parked)
        #expect(row == .noRow)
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
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        let room = try TestRooms.r()
        let sends = (1...3).map { newIntent(SendKind.self, SendPayload(room: room, body: "message \($0)", txnId: .generate())) }
        let time = ManualTimeSource()
        let offline = try EngineHarness(
            owner: try await fixture.owner(), server: server, conditions: TestConditions(path: .unsatisfied),
            time: time.timeSource)
        for send in sends {
            _ = try await offline.insert(send)
        }
        let offlineEngine = offline.engine()
        _ = try await offlineEngine.runUntilQuiescent()
        let headStepOffline = try await offline.owner.header(sends[0].id).step
        let requestsOffline = await server.requests.count
        await offlineEngine.stop()
        await offline.owner.release()
        let online = try EngineHarness(owner: try await fixture.owner(role: .host), server: server, time: time.timeSource)
        let onlineEngine = online.engine()

        // Act
        _ = try await onlineEngine.runUntilQuiescent()
        let rows = try await online.owner.allIntents()
        await onlineEngine.stop()

        // Assert
        #expect(headStepOffline == SendStep.freeze.rawValue)
        #expect(requestsOffline == 0)
        #expect(rows.isEmpty)
        #expect(await server.timeline == ["message 1", "message 2", "message 3"])
        #expect(await server.requests(of: .send).map(\.key) == sends.map(\.payload.txnId.rawValue))
    }
}
