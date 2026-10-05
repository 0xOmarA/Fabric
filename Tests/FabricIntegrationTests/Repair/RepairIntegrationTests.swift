import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// Quarantine, gap fill and per-room repair against tuwunel through the fault proxy (DC 6.9, 7.4, backbone
/// 2.7), with Bob's history written by nio and Alice's second device, also nio, reading it. tuwunel is the
/// oracle of the room's order (`/messages`), state (`/state`) and counts (`unread_notifications`).
@Suite(.serialized, .scratchDirectory)
struct RepairIntegrationTests {
    /// BB-A14: a test hook throws in one room's ingest of a batch carrying Bob's mention, sent after Alice's
    /// second device read up to the previous event. Other rooms commit; the room's live end is sealed behind a
    /// `quarantined` gap; with the hook armed for two more batches the room keeps one `quarantine` row, and
    /// `quarantine_item` rows (one per key) appear only for the batch whose residue throws too; the next
    /// non-limited batch is appended after the gap, never contiguously; the gap fill places the quarantined
    /// events before the newer ones in `/messages` order, each once; the receipt the quarantined delta carried
    /// leaves the events read elsewhere uncounted and the mention highlighted once, exactly as tuwunel counts;
    /// the repair then restores the room's state to `/state` and deletes the quarantine rows without touching
    /// the timeline. Weaker oracle for "notified once": PN's ledger is W7.2's, so the test checks what the
    /// ledger evaluates (one placement per event) and the counts that come from the same classification.
    @Test func failingRoomIsQuarantinedAndRepaired() async throws {
        try await HistoryFixture.with(suite: "w52-bba14") { fixture in
            // Arrange
            let room = try await fixture.sharedRoom(name: "quarantined")
            let other = try await fixture.sharedRoom(name: "unaffected")
            try await fixture.syncer.sync(limit: 50)
            let readElsewhere = try await fixture.bobSends(5, prefix: "read elsewhere", in: room)
            try await fixture.sendReadReceipt(from: fixture.aliceElsewhere, on: readElsewhere[4], in: room)
            let mention = try await fixture.bobMentionsAlice(in: room)
            let unaffected = try await fixture.bob.sendText("still committed", to: other)
            await fixture.syncer.failRooms([room])

            // Act
            let first = try await fixture.syncer.sync(limit: 50)
            let sealed = try await fixture.storedOrder(of: room)
            let otherOrder = try await fixture.storedOrder(of: other)
            try await fixture.bobSends(2, prefix: "while armed", in: room)
            try await fixture.syncer.sync(limit: 50)
            let itemsBeforeResidueFault = try await fixture.quarantineItemKeys(of: room)
            try await fixture.putRoomAccountData("org.fabric.test.note", content: ["kept": true], in: room)
            try await fixture.bob.sendText("residue faults too", to: room)
            try await fixture.withFailing("sync.quarantineResidue") { try await fixture.syncer.sync(limit: 50) }
            let quarantined = try await fixture.quarantine(of: room)
            let items = try await fixture.quarantineItemKeys(of: room)
            await fixture.syncer.failRooms([])
            let newer = try await fixture.bobSends(2, prefix: "newer", in: room)
            let resumed = try await fixture.syncer.sync(limit: 50)
            let appended = try await fixture.storedOrder(of: room)
            let gap = try #require(appended.mainGaps.last.flatMap(GapIDs.parse))
            let fill = await fixture.run(try await fixture.createGapFill(gap, in: room))
            let filled = try await fixture.storedOrder(of: room)
            let counts = try await fixture.unread(of: room)
            let repair = try await fixture.liveRepair(of: room)
            let repaired = await fixture.run(repair)
            let afterRepair = try await fixture.storedOrder(of: room)
            let state = try await fixture.storedState(of: room)
            let serverState = try await fixture.serverState(of: room)
            let quarantineAfter = try await fixture.quarantine(of: room)
            let itemsAfter = try await fixture.quarantineItemKeys(of: room)
            let health = try await fixture.health(of: room)
            let server = try await fixture.serverOrder(of: room)

            // Assert
            guard case .quarantined(let outcome) = first.rooms[room], case .repairQueued = outcome.repair else {
                Issue.record("the room was not quarantined with a repair queued: \(String(describing: first.rooms[room]))")
                return
            }
            #expect(outcome.residue == .applied)
            #expect(otherOrder.mainEvents.last == unaffected.rawValue)
            #expect(sealed.main.last.map { $0.hasPrefix("gap:") && $0.hasSuffix(":\(GapCause.quarantined.rawValue)") } == true)
            #expect(!sealed.mainEvents.contains(mention.rawValue))
            guard case .quarantined(let record) = quarantined else {
                Issue.record("no quarantine row")
                return
            }
            #expect(record.deltas == 3)
            #expect(itemsBeforeResidueFault.isEmpty)
            #expect(items == ["accountData:org.fabric.test.note"])
            #expect(resumed.limited[room].map { $0 != .limited } == true)
            #expect(appended.main.suffix(3).first.map { $0.hasPrefix("gap:") } == true)
            #expect(Array(appended.main.suffix(2)) == newer.map(\.rawValue))
            #expect(fill == .succeeded || fill == .removed)
            #expect(filled.mainEvents == server)
            #expect(filled.interiorGaps.isEmpty)
            let tuwunel = try #require(resumed.serverUnread[room])
            #expect(tuwunel == ServerUnread(notifications: 6, highlights: 1))
            guard case .counted(let local) = counts else {
                Issue.record("no counts")
                return
            }
            #expect(local.total.notify == .exact(Int(tuwunel.notifications)))
            #expect(local.total.highlight == .exact(Int(tuwunel.highlights)))
            #expect(repaired == .succeeded || repaired == .removed)
            #expect(afterRepair == filled)
            #expect(state == serverState)
            #expect(quarantineAfter == .clear)
            #expect(itemsAfter.isEmpty)
            #expect(health == .healthy)
        }
    }

    /// C20 (R3-INTEGRITY-01): one room's quarantined delta is limited (30 events, a timeline limit of 10) and
    /// another's is not (3 events); each room's gap fill runs before any later batch for it, and places every
    /// event the server sent after the last applied batch, once, in `/messages` order, so the whole timeline
    /// equals the server's; a later batch then lands after them.
    @Test func quarantinedBatchBecomesGapFilledInServerOrder() async throws {
        try await HistoryFixture.with(suite: "w52-c20") { fixture in
            // Arrange
            let limitedRoom = try await fixture.sharedRoom(name: "limited")
            let shortRoom = try await fixture.sharedRoom(name: "short")
            try await fixture.syncer.sync(limit: 50)
            try await fixture.bobSends(30, prefix: "limited", in: limitedRoom)
            try await fixture.bobSends(3, prefix: "short", in: shortRoom)
            await fixture.syncer.failRooms([limitedRoom, shortRoom])
            let quarantinedSync = try await fixture.syncer.sync(limit: 10)
            await fixture.syncer.failRooms([])

            // Act
            var fills: [IntentOutcome] = []
            for room in [limitedRoom, shortRoom] {
                let gap = try #require(try await fixture.storedOrder(of: room).mainGaps.last.flatMap(GapIDs.parse))
                fills.append(await fixture.run(try await fixture.createGapFill(gap, in: room)))
            }
            let limitedFilled = try await fixture.storedOrder(of: limitedRoom)
            let shortFilled = try await fixture.storedOrder(of: shortRoom)
            let limitedServer = try await fixture.serverOrder(of: limitedRoom)
            let shortServer = try await fixture.serverOrder(of: shortRoom)
            let later = try await fixture.bob.sendText("later", to: limitedRoom)
            try await fixture.syncer.sync(limit: 10)
            let limitedLater = try await fixture.storedOrder(of: limitedRoom)

            // Assert
            #expect(quarantinedSync.limited[limitedRoom] == .limited)
            #expect(quarantinedSync.limited[shortRoom].map { $0 != .limited } == true)
            #expect(fills.allSatisfy { $0 == .succeeded || $0 == .removed })
            #expect(limitedFilled.mainEvents == limitedServer)
            #expect(shortFilled.mainEvents == shortServer)
            #expect(limitedFilled.interiorGaps.isEmpty)
            #expect(shortFilled.interiorGaps.isEmpty)
            #expect(limitedLater.mainEvents == limitedServer + [later.rawValue])
            #expect(Set(limitedLater.mainEvents).count == limitedLater.mainEvents.count)
        }
    }

    /// C23: a store whose room shows the wrong name, a false encryption state and wrong counts, with the name's
    /// state row gone, is found by one cycle of the production audit and fixed by one repair: the state equals
    /// tuwunel's `/state`, the name is the room's `m.room.name`, the room shows unencrypted as `/state` says,
    /// and the counts equal tuwunel's `unread_notifications` (Alice reads Bob's first message before his next
    /// three arrive, so tuwunel, which counts from the receipt's arrival, and the spec, which counts from its
    /// position, agree); a second cycle of the audit finds nothing in any room.
    @Test func corruptedNameEncryptionCountRepairedWithinOneCycle() async throws {
        try await HistoryFixture.with(suite: "w52-c23") { fixture in
            // Arrange
            let room = try await fixture.sharedRoom(name: "Lounge")
            try await fixture.syncer.sync(limit: 50)
            let read = try await fixture.bob.sendText("read", to: room)
            _ = try await fixture.net.instance.request(
                RawAdminRequest(method: .post, path: "/_matrix/client/v3/rooms/\(room.rawValue)/receipt/m.read/\(read.rawValue)", body: [:]),
                as: fixture.net.alice
            ).requiring(status: 200..<300, path: "receipt")
            try await fixture.bobSends(3, prefix: "unread", in: room)
            let synced = try await fixture.syncer.sync(limit: 50)
            let tuwunel = try #require(synced.serverUnread[room])
            try await fixture.corruptNameEncryptionAndCounts(of: room)
            let corrupted = try await fixture.summary(of: room)

            // Act
            let audit = try await fixture.auditCycle()
            let degraded = try await fixture.health(of: room)
            let repaired = await fixture.run(try await fixture.liveRepair(of: room))
            let summary = try await fixture.summary(of: room)
            let counts = try await fixture.unread(of: room)
            let state = try await fixture.storedState(of: room)
            let serverState = try await fixture.serverState(of: room)
            let secondAudit = try await fixture.auditCycle()
            let health = try await fixture.health(of: room)

            // Assert
            guard case .summarised(let before) = corrupted, case .summarised(let after) = summary, case .counted(let local) = counts else {
                Issue.record("summary or counts missing: \(corrupted) \(summary) \(counts)")
                return
            }
            #expect(before.displayName == .named(UserText("Corrupted")))
            #expect(Set(audit[room] ?? []) == [RoomSummary.name, UnreadCounts.name])
            #expect(audit.filter { $0.key != room && !$0.value.isEmpty } == [:])
            guard case .degraded(let record) = degraded else {
                Issue.record("the audit did not degrade the room: \(degraded)")
                return
            }
            #expect(record.reason == .projectionMismatch)
            #expect(repaired == .succeeded || repaired == .removed)
            #expect(state == serverState)
            #expect(serverState.contains { $0.hasPrefix("m.room.name||") })
            #expect(!serverState.contains { $0.hasPrefix("m.room.encryption|") })
            #expect(after.displayName == .named(UserText("Lounge")))
            #expect(after.encryption == .unencrypted)
            #expect(tuwunel == ServerUnread(notifications: 3, highlights: 0))
            #expect(local.total.notify == .exact(Int(tuwunel.notifications)))
            #expect(local.total.highlight == .exact(Int(tuwunel.highlights)))
            #expect(secondAudit.keys.contains(room))
            #expect(secondAudit.filter { !$0.value.isEmpty } == [:])
            #expect(health == .healthy)
        }
    }

    /// DC 18 "orphaned spill files" (backbone 2.1): a repair's `fetchState` writes tuwunel's `/state` to the
    /// intent's spill file, `applyState` reads it, and once the repair succeeded no file is left in
    /// `staging/spill/`; the room's state equals `/state`.
    @Test func succeededRepairLeavesNoSpillFile() async throws {
        try await HistoryFixture.with(suite: "w52-spill") { fixture in
            // Arrange
            let room = try await fixture.sharedRoom(name: "spilled")
            try await fixture.syncer.sync(limit: 50)
            var repair = StepwiseRepair(fixture, room: room)

            // Act
            try await repair.advance()
            try await repair.advance()
            let afterFetch = repair.step
            let spilled = (try? FileManager.default.attributesOfItem(atPath: repair.spillFile.path(percentEncoded: false))[.size] as? Int) ?? 0
            try await repair.finish()
            let left = repair.spillDirectory
            let state = try await fixture.storedState(of: room)
            let serverState = try await fixture.serverState(of: room)

            // Assert
            #expect(afterFetch == .applyState)
            #expect(spilled > 0)
            #expect(repair.state == .succeeded)
            #expect(left.isEmpty)
            #expect(state == serverState)
        }
    }

    /// DC 18 "terminal intents block successors" (backbone 4.2): the first repair's `GET /state` is refused
    /// for good (the proxy answers 403), so it fails and leaves the room degraded; the next report queues a new
    /// repair under the same key, which succeeds against tuwunel and leaves the room healthy with `/state`.
    @Test func failedRepairDoesNotBlockNextRepairOfTheRoom() async throws {
        try await HistoryFixture.with(suite: "w52-failed") { fixture in
            // Arrange
            let room = try await fixture.sharedRoom(name: "refused")
            try await fixture.syncer.sync(limit: 50)
            try await fixture.net.proxy.addRule(
                ProxyMatch(method: .get, path: "^/_matrix/client/v3/rooms/[^/]+/state$"),
                .replace(ReplacementResponse(status: 403, body: .json(["errcode": "M_FORBIDDEN", "error": "no"])), forward: .never), times: 1)
            let anomalies = fixture.anomalies

            // Act
            let firstReport = try await fixture.write { txn throws(StoreFailure) in
                try anomalies.report(.userRequested, room: room, trace: .random(), in: &txn)
            }
            guard case .repairQueued(let firstRepair) = firstReport else {
                Issue.record("no repair queued: \(firstReport)")
                return
            }
            let first = await fixture.run(firstRepair)
            let degraded = try await fixture.health(of: room)
            let secondReport = try await fixture.write { txn throws(StoreFailure) in
                try anomalies.report(.userRequested, room: room, trace: .random(), in: &txn)
            }
            guard case .repairQueued(let secondRepair) = secondReport else {
                Issue.record("the failed repair blocked the next one: \(secondReport)")
                return
            }
            let second = await fixture.run(secondRepair)
            let health = try await fixture.health(of: room)
            let state = try await fixture.storedState(of: room)
            let serverState = try await fixture.serverState(of: room)

            // Assert
            #expect(first == .failed(.rejected(try ErrorCode("M_FORBIDDEN"))))
            guard case .degraded(let record) = degraded else {
                Issue.record("the failed repair left the room \(degraded)")
                return
            }
            #expect(record.repairs == 1)
            #expect(secondRepair != firstRepair)
            #expect(second == .succeeded || second == .removed)
            #expect(health == .healthy)
            #expect(state == serverState)
        }
    }
}
