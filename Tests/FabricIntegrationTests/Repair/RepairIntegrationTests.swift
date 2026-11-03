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
/// 2.7), with Bob's history and Alice's reading elsewhere written as raw HTTP straight to tuwunel. tuwunel is the
/// oracle of the room's order (`/messages`), state (`/state`) and counts (`unread_notifications`).
///
/// Each test is a tenant of the shared server. The gap fills and repairs run on an intent engine over the
/// coordinator's manual clocks with no jitter (`RoomHistoryScenario.run`), driven until it is idle: a fill or repair
/// that needed a retry would end `engineStopped` at once instead of waiting out a real backoff. The refused snapshot
/// and the spill file's lifecycle are proven against a scripted server in FabricSyncTests (`RoomRepairTests`).
@Suite(.scratchDirectory)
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
        try await HistoryFixture.with { fixture in
            // Arrange
            let room = try await fixture.sharedRoom(name: "quarantined")
            let other = try await fixture.sharedRoom(name: "unaffected")
            try await fixture.syncer.sync(limit: 50)
            let readElsewhere = try await fixture.bobSends(5, prefix: "read elsewhere", in: room)
            try await fixture.sendReadReceipt(as: try await fixture.secondDevice(), on: readElsewhere[4], in: room)
            let mention = try await fixture.bobMentionsAlice(in: room)
            let unaffected = try await fixture.bobSends("still committed", in: other)
            await fixture.syncer.failRooms([room])

            // Act
            let first = try await fixture.syncer.sync(limit: 50)
            let sealed = try await fixture.storedOrder(of: room)
            let otherOrder = try await fixture.storedOrder(of: other)
            try await fixture.bobSends(2, prefix: "while armed", in: room)
            try await fixture.syncer.sync(limit: 50)
            let itemsBeforeResidueFault = try await fixture.quarantineItemKeys(of: room)
            try await fixture.putRoomAccountData("org.fabric.test.note", content: ["kept": true], in: room)
            try await fixture.bobSends("residue faults too", in: room)
            try await fixture.withFailing("sync.quarantineResidue") { try await fixture.syncer.sync(limit: 50) }
            let quarantined = try await fixture.quarantine(of: room)
            let items = try await fixture.quarantineItemKeys(of: room)
            await fixture.syncer.failRooms([])
            let newer = try await fixture.bobSends(2, prefix: "newer", in: room)
            let resumed = try await fixture.syncer.sync(limit: 50)
            let appended = try await fixture.storedOrder(of: room)
            let gap = try #require(appended.mainGaps.last.flatMap(GapIDs.parse))
            let fill = try await fixture.run(try await fixture.createGapFill(gap, in: room))
            let filled = try await fixture.storedOrder(of: room)
            let counts = try await fixture.unread(of: room)
            let repair = try await fixture.liveRepair(of: room)
            let repaired = try await fixture.run(repair)
            let afterRepair = try await fixture.storedOrder(of: room)
            let spillLeft = try fixture.spillFiles()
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
            #expect(spillLeft.isEmpty)
            #expect(health == .healthy)
        }
    }

    /// C20 (R3-INTEGRITY-01): one room's quarantined delta is limited (30 events, a timeline limit of 10) and
    /// another's is not (3 events); each room's gap fill runs before any later batch for it, and places every
    /// event the server sent after the last applied batch, once, in `/messages` order, so the whole timeline
    /// equals the server's; a later batch then lands after them.
    @Test func quarantinedBatchBecomesGapFilledInServerOrder() async throws {
        try await HistoryFixture.with { fixture in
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
                fills.append(try await fixture.run(try await fixture.createGapFill(gap, in: room)))
            }
            let limitedFilled = try await fixture.storedOrder(of: limitedRoom)
            let shortFilled = try await fixture.storedOrder(of: shortRoom)
            let limitedServer = try await fixture.serverOrder(of: limitedRoom)
            let shortServer = try await fixture.serverOrder(of: shortRoom)
            let later = try await fixture.bobSends("later", in: limitedRoom)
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
        try await HistoryFixture.with { fixture in
            // Arrange
            let room = try await fixture.sharedRoom(name: "Lounge")
            try await fixture.syncer.sync(limit: 50)
            let read = try await fixture.bobSends("read", in: room)
            _ = try await fixture.net.server.request(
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
            let repaired = try await fixture.run(try await fixture.liveRepair(of: room))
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
}
