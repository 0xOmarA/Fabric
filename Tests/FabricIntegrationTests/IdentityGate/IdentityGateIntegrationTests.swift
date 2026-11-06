import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricJSON
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestStore
import FabricWork
import Foundation
import Testing

/// The identity gate and its containment against tuwunel (EI 1.7): the key-counter jump at a boot change, the
/// marker edit's rebase after a lost response, relaunches that change nothing, and the gate's own lane.
/// Level L1 (tuwunel, nio, the fault proxy).
@Suite(.scratchDirectory)
struct IdentityGateIntegrationTests {
    /// Store and Keychain are snapshotted together; in the timeline that follows, a peer claims 30 one-time keys
    /// and Fabric uploads 30 replacements. After both are reverted and the Mac reboots, the acquisition jumps
    /// the counter to 2^32 and the gate is confirmed; the peer claims 30 more keys, which empties the server of
    /// the snapshot's keys and leaves 20 of the discarded timeline's. The replacements the restored store
    /// uploads then carry IDs above every discarded ID, so tuwunel, which silently skips a known ID (T1), keeps
    /// all 30: the upload response reports 50 keys, not 30.
    @Test
    func bootChangeJumpsKeyCounterPastAnyDiscardedId() async throws {
        try await GateScenario.with { scenario in
            // Arrange
            let carol = try await scenario.register("carol")
            await scenario.device.release()
            let storeSnapshot = try scenario.device.snapshotStore(named: "volume-snapshot")
            let itemSnapshot = try #require(scenario.device.keychain.value(of: scenario.device.item))
            try await scenario.device.acquire()
            let publishedBefore = Set(try await scenario.device.owner.preKeyIds(.oneTime, .published))
            try await scenario.claimAliceKeys(30, as: carol)
            try await scenario.sync()
            try await scenario.device.owner.settle()
            let discarded = Set(try await scenario.device.owner.preKeyIds(.oneTime, .published)).subtracting(publishedBefore)
            await scenario.device.release()
            try scenario.device.restoreStore(storeSnapshot)
            scenario.device.keychain.place(scenario.device.item, bytes: itemSnapshot)
            scenario.device.host.reboot()
            let acquisition = try await scenario.device.acquireAndRun()
            let restoredPublished = Set(try await scenario.device.owner.preKeyIds(.oneTime, .published))
            try await scenario.claimAliceKeys(30, as: carol)

            // Act
            try await scenario.sync()
            try await scenario.device.owner.settle()

            // Assert
            guard case .owned(.bootSessionChanged(let change)) = acquisition else {
                Issue.record("expected a boot-session change, got \(acquisition)")
                return
            }
            let uploaded = Set(try await scenario.device.owner.preKeyIds(.oneTime, .published)).subtracting(restoredPublished)
            let discardedTop = try #require(discarded.map(\.counter.value).max())
            #expect(change.keyCounter.value == 1 << 32)
            #expect(try await scenario.device.owner.binding().gate == .confirmed)
            #expect(discarded.count == 30)
            #expect(uploaded.count == 30)
            #expect(uploaded.isDisjoint(with: discarded))
            #expect(uploaded.allSatisfy { $0.counter.value >= 1 << 32 && $0.counter.value > discardedTop })
            guard case .found(let report) = try await scenario.device.owner.oneTimeKeyReport() else {
                Issue.record("no authoritative count was recorded")
                return
            }
            #expect(report.signedCount == 50)
        }
    }

    /// The response to the marker's `PUT` is lost (the owner dies after tuwunel answered). The next owner never
    /// resends the frozen content: it fetches the marker again and re-checks the precondition at once, with the clock
    /// unmoved (a new engine makes every live intent due on acquisition; no retry timer survives the kill).
    /// Unchanged, the marker already names this store at its watermark and the gate is confirmed without a second write;
    /// replaced in the meantime by another store's marker, the store is retired as an identity conflict and the
    /// other store's marker stays (attack R2-INTEGRITY-10's audit).
    @Test(arguments: MarkerMeanwhile.allCases)
    func lostMarkerResponseRebasesAndRechecks(_ meanwhile: MarkerMeanwhile) async throws {
        try await GateScenario.with { scenario in
            // Arrange
            await scenario.device.release()
            scenario.device.host.reboot()
            guard case .owned(.bootSessionChanged(let change)) = try await scenario.device.acquire() else {
                Issue.record("expected a boot-session change")
                return
            }
            let writesBefore = scenario.sender.requests(.setAccountData).count
            scenario.sender.holdNext(.setAccountData)
            try await scenario.device.owner.run(untilSignalled: scenario.sender.held)
            try await meanwhile.apply(to: scenario)
            let markerAfterLoss = try await scenario.markerOnServer()
            let mark = try await scenario.logMark()
            let advanced = scenario.device.driver.advances.count

            // Act
            let outcome = try await scenario.device.owner.outcome(of: try #require(change.confirmation.intent))

            // Assert
            let markerRequests = try await scenario.markerRequests(since: mark)
            #expect(scenario.sender.requests(.setAccountData).count == writesBefore + 1)
            #expect(markerRequests.map(\.method) == ["GET"])
            #expect(scenario.device.driver.advances.since(advanced) == [])
            #expect(try await scenario.markerOnServer() == markerAfterLoss)
            switch meanwhile {
            case .unchanged:
                #expect(outcome == .removed || outcome == .succeeded)
                #expect(try await scenario.device.owner.binding().gate == .confirmed)
                #expect(try await scenario.device.stage() == .active)
            case .replacedByAnotherStore:
                #expect(outcome == .failed(.preconditionFailed))
                #expect(try await scenario.device.owner.binding().gate == .pending)
                #expect(try await scenario.device.stage() == .retired(.storeIdentityConflict))
            }
        }
    }

    /// A relaunch in the same boot session (a handover, an agent restart) costs nothing: the acquisition finds
    /// the boot session handled, sends no marker request, leaves the gate confirmed and the counter where it
    /// was, and the next message uses the same outbound session at the next index; nio decrypts it (C31, R1-P9).
    @Test
    func relaunchDoesNotRotateOrGate() async throws {
        try await GateScenario.with { scenario in
            // Arrange
            let nio = try await scenario.nio(try await scenario.register("bob"))
            let room = try await scenario.encryptedRoom(createdBy: nio)
            let first = try await scenario.send("before the relaunch", to: room)
            let counterBefore = try await scenario.device.owner.keyCounter()
            let bindingBefore = try await scenario.device.owner.binding()
            await scenario.device.release()
            let mark = try await scenario.logMark()

            // Act
            let acquisition = try await scenario.device.acquireAndRun()
            let second = try await scenario.send("after the relaunch", to: room)

            // Assert
            try await nio.syncOnce()
            let received = try await nio.waitForMessage(body: "after the relaunch")
            await nio.stop()
            #expect(acquisition == .owned(.sameBootSession(.confirmed)))
            #expect(try await scenario.markerRequests(since: mark).isEmpty)
            #expect(second.session == first.session)
            #expect(second.index == first.index + 1)
            #expect(try await scenario.device.owner.keyCounter() == counterBefore)
            #expect(try await scenario.device.owner.binding().bootSession == bindingBefore.bootSession)
            #expect(try received.data.decode(Bool.self, at: "decrypted"))
        }
    }

    /// BB-A26 (integration variant): an account operation parked on user-interactive authentication heads
    /// `.serial(.accountSecurity)`. After a reboot the gate is pending; its confirmation runs on its own lane
    /// all the same, the gate is confirmed, and an encrypted message goes out on a new session and decrypts for
    /// nio, while the operation stays parked (attack R1-IC-02).
    @Test
    func parkedAccountSecurityHeadNeverBlocksOutboundCrypto() async throws {
        try await GateScenario.with { scenario in
            // Arrange
            let nio = try await scenario.nio(try await scenario.register("bob"))
            let room = try await scenario.encryptedRoom(createdBy: nio)
            let before = try await scenario.send("before the reboot", to: room)
            let parked = try await scenario.parkDeletionOfSecondDevice()
            await scenario.device.release()
            scenario.device.host.reboot()
            guard case .owned(.bootSessionChanged(let change)) = try await scenario.device.acquire() else {
                Issue.record("expected a boot-session change")
                return
            }

            // Act
            let confirmation = try await scenario.device.owner.outcome(of: try #require(change.confirmation.intent))
            let after = try await scenario.send("behind a parked account operation", to: room)

            // Assert
            try await nio.syncOnce()
            let received = try await nio.waitForMessage(body: "behind a parked account operation")
            await nio.stop()
            #expect(confirmation == .removed || confirmation == .succeeded)
            #expect(try await scenario.device.owner.binding().gate == .confirmed)
            #expect(try await scenario.device.owner.state(of: parked) == .parked)
            #expect(after.session != before.session)
            #expect(try received.data.decode(Bool.self, at: "decrypted"))
        }
    }
}

/// What happens to the marker between the lost response and the next owner.
enum MarkerMeanwhile: CaseIterable, Sendable {
    /// Nothing: the lost write landed and stays.
    case unchanged
    /// Another store of the same device writes its own marker.
    case replacedByAnotherStore

    /// Applies the change on the server.
    func apply(to scenario: GateScenario) async throws {
        switch self {
        case .unchanged: break
        case .replacedByAnotherStore:
            try await scenario.putMarker(["store_id": "ffeeddccbbaa99887766554433221100", "watermark": 0, "v": 1])
        }
    }
}
