import FabricCore
import FabricCrypto
@testable import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import Testing

/// Who a withheld notice counts for and what it does (EI 1.16, 1.20). Notices arrive in clear (the specification's
/// `m.room_key.withheld` and every client's), so the one fact the server vouches for is the to-device sender: a notice
/// names the reason only for that user's messages, and it never stops anything. The key request to this account's other
/// devices and the backup lookup go on as for any missing key, and a key that comes later makes the message readable. A
/// notice over the Olm channel of the device that created the session outweighs one in clear.
@Suite(.scratchDirectory)
struct WithheldNoticeRuleTests {
    /// Bob's own notice in clear names the reason of his message already waiting and of the one that arrives after it,
    /// and the Mac still asks its other devices for the key: one request, its intent queued. When the key comes, both
    /// messages are readable.
    @Test func aSendersNoticeInClearNamesTheReasonAndTheMacStillAsksItsOtherDevices() async throws {
        // Arrange
        let unit = try await KeySharingTests.ownDevices()
        let bob = try UserId("@bob:fabric.test")
        let creator = try UnitCreator.of(bob)
        let initial = try Megolm.newOutbound()
        var session = initial
        let id = try MegolmSessionIdText.of(initial)
        let before = try await unit.events(["$before:fabric.test"], from: bob, session: &session)
        _ = try await unit.decrypt(before)

        // Act
        let summary = try await DecryptionServiceTests.applyToDevice(
            [DecryptionServiceTests.withheld(session: id, room: unit.room, sender: creator, from: bob)], in: unit)
        let after = try await unit.events(["$after:fabric.test"], from: bob, session: &session)
        _ = try await unit.decrypt(after)
        let shown = [try await unit.reason(of: before[0]), try await unit.reason(of: after[0])]
        let request = try await unit.read { txn throws(StoreFailure) in try KeyRequestStore.request(for: id, in: txn) }
        let intents = try await unit.unit.intents(of: RequestKeyKind.id)
        _ = try await unit.deliver(initial, creator: creator, provenance: .backup(try BackupVersion("1")))

        // Assert
        #expect(summary.withheldNotices == 1)
        #expect(shown == [.withheld(.unverified), .withheld(.unverified)])
        guard case .found(let asked) = request else {
            Issue.record("the notice stopped the key request to the other devices")
            return
        }
        #expect(asked.state == .pending)
        #expect(intents == 1)
        for event in before + after {
            guard case .decrypted = try await unit.read(event) else {
                Issue.record("the key came and \(event.id) still shows \(String(describing: try await unit.reason(of: event)))")
                continue
            }
        }
    }

    /// Bob's notice in clear arrives before his message, and the key backup holds the key: the message shows Bob's reason
    /// while the Mac asks the backup for the session, and the backup's answer makes it readable.
    @Test func aSendersNoticeNeverStopsTheBackupLookup() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make(backup: true)
        let backup = try await UnitBackup.make(on: unit)
        let room = unit.room
        let version = backup.version
        try await unit.write { txn throws(StoreFailure) in
            try RestoreProgressStore.markRestored(try txn.intern(room), version: version, imported: 0, rejected: 0, in: &txn)
        }
        let bob = try UserId("@bob:fabric.test")
        let creator = try UnitCreator.of(bob)
        var session = try Megolm.newOutbound()
        let copy = try UnitBackup.copy(of: session, createdBy: creator, for: backup.key.publicKey)
        let id = try MegolmSessionIdText.of(session)
        _ = try await DecryptionServiceTests.applyToDevice(
            [DecryptionServiceTests.withheld(session: id, room: unit.room, sender: creator, from: bob)], in: unit)

        // Act
        let message = try await unit.events(["$m:fabric.test"], from: bob, session: &session)
        _ = try await unit.decrypt(message)
        let shown = try await unit.reason(of: message[0])
        let fetches = try await unit.unit.intents(of: BackupFetchKind.id)
        try await backup.applyFetched(copy, session: id, room: unit.room, on: unit)

        // Assert
        #expect(shown == .withheld(.unverified))
        #expect(fetches == 1, "the notice stopped the backup lookup")
        guard case .decrypted = try await unit.read(message[0]) else {
            Issue.record("the backup's copy came and the message still shows \(String(describing: try await unit.reason(of: message[0])))")
            return
        }
    }

    /// Mallory sends notices about Bob's session, one before Bob's first message arrives and one after it: neither names
    /// the reason of Bob's messages, which wait for their key as any other. (Before, a notice was looked up by session
    /// alone, so Mallory's first notice labelled Bob's message withheld.)
    @Test func aNoticeFromAnotherUserNamesNothingWhicheverComesFirst() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let bob = try UserId("@bob:fabric.test")
        let mallory = try UserId("@mallory:fabric.test")
        let creator = try UnitCreator.of(bob)
        let initial = try Megolm.newOutbound()
        var session = initial
        let id = try MegolmSessionIdText.of(initial)
        let notice = { (code: String) in DecryptionServiceTests.withheld(session: id, room: unit.room, sender: creator, from: mallory, code: code) }

        // Act
        let first = try await DecryptionServiceTests.applyToDevice([notice("m.unverified")], in: unit)
        let early = try await unit.events(["$early:fabric.test"], from: bob, session: &session)
        _ = try await unit.decrypt(early)
        let second = try await DecryptionServiceTests.applyToDevice([notice("m.blacklisted")], in: unit)
        let late = try await unit.events(["$late:fabric.test"], from: bob, session: &session)
        _ = try await unit.decrypt(late)

        // Assert
        #expect(first.withheldNotices == 1)
        #expect(second.withheldNotices == 1)
        #expect(try await unit.reason(of: early[0]) == .keyNotYetReceived)
        #expect(try await unit.reason(of: late[0]) == .keyNotYetReceived)
    }

    /// Bob's notice changes no message whose held copy starts too late (it says more than the notice) and decrypts
    /// nothing.
    @Test func aNoticeLeavesAHeldCopyThatStartsTooLateAndDecryptsNothing() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let bob = try UserId("@bob:fabric.test")
        let creator = try UnitCreator.of(bob)
        let late = try Megolm.newOutbound()
        var lateSession = late
        let ratcheted = try await unit.events(["$r:fabric.test", "$r2:fabric.test"], from: bob, session: &lateSession)
        _ = try await unit.deliver(late, at: 1, creator: creator, provenance: .backup(try BackupVersion("1")))
        _ = try await unit.decrypt(ratcheted)
        let decryptions = unit.decryption.meter.megolmDecryptions

        // Act
        _ = try await DecryptionServiceTests.applyToDevice(
            [DecryptionServiceTests.withheld(session: try MegolmSessionIdText.of(late), room: unit.room, sender: creator, from: bob)], in: unit)

        // Assert
        #expect(try await unit.reason(of: ratcheted[0]) == .ratchetedPastIndex(firstKnown: MessageIndex(1)))
        #expect(unit.decryption.meter.megolmDecryptions == decryptions)
    }

    /// Bob's notice over the Olm channel of the device whose key it names outweighs his notice in clear, in either order;
    /// one over another of his devices' channels weighs as one in clear, and the newest of those wins.
    @Test(arguments: [true, false]) func theCreatorsChannelOutweighsANoticeInClear(olmFirst: Bool) async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let bob = try UserId("@bob:fabric.test")
        let creator = try UnitCreator.of(bob)
        let other = try UnitCreator.of(bob)
        let initial = try Megolm.newOutbound()
        var session = initial
        let id = try MegolmSessionIdText.of(initial)
        let message = try await unit.events(["$m:fabric.test"], from: bob, session: &session)
        _ = try await unit.decrypt(message)
        let room = unit.room
        let apply = { (code: String, channel: WithheldChannel) in
            let content = DecryptionServiceTests.withheldContent(session: id, room: room, sender: creator, code: code)
            _ = try await unit.write { txn throws(StoreFailure) in try WithheldNotices.apply(content, from: bob, over: channel, in: &txn) }
        }

        // Act
        if olmFirst {
            try await apply("m.blacklisted", .olm(creator.curve))
            try await apply("m.unverified", .plaintext)
        } else {
            try await apply("m.unverified", .plaintext)
            try await apply("m.blacklisted", .olm(creator.curve))
        }
        let both = try await unit.reason(of: message[0])
        try await apply("m.unauthorised", .olm(other.curve))
        let afterOther = try await unit.reason(of: message[0])

        // Assert
        #expect(both == .withheld(.blacklisted))
        #expect(afterOther == .withheld(.blacklisted))
    }

    /// A notice over another of Bob's devices' channels, alone, names the reason as one in clear does.
    @Test func aNoticeOverAnotherOfTheSendersChannelsCountsAsOneInClear() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let bob = try UserId("@bob:fabric.test")
        let creator = try UnitCreator.of(bob)
        let other = try UnitCreator.of(bob)
        let initial = try Megolm.newOutbound()
        var session = initial
        let id = try MegolmSessionIdText.of(initial)
        let message = try await unit.events(["$m:fabric.test"], from: bob, session: &session)
        _ = try await unit.decrypt(message)
        let content = DecryptionServiceTests.withheldContent(session: id, room: unit.room, sender: creator, code: "m.unauthorised")

        // Act
        _ = try await unit.write { txn throws(StoreFailure) in try WithheldNotices.apply(content, from: bob, over: .olm(other.curve), in: &txn) }
        _ = try await DecryptionServiceTests.applyToDevice(
            [DecryptionServiceTests.withheld(session: id, room: unit.room, sender: creator, from: bob, code: "m.unverified")], in: unit)

        // Assert
        #expect(try await unit.reason(of: message[0]) == .withheld(.unverified))
    }
}
