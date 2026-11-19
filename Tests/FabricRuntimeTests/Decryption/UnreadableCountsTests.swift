import FabricCore
import FabricCrypto
@testable import FabricE2EE
import FabricProtocol
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Testing

/// What the decryption logs count for the owner's report of 2026-11-17 (messages waiting for their key on every
/// screenful): the unreadable events of a batch or page by the relation they name in the clear, so the log tells how
/// many waiting rows were never messages of their own; and the waiting events a delivered key should have decrypted
/// and did not, so a key that arrived and was not applied shows as an error.
@Suite(.scratchDirectory)
struct UnreadableCountsTests {
    /// Five unreadable events, one of each relation (none, a thread reply, a reaction, an edit, a reference), are
    /// counted once each by relation, and the summary's public line names the counts.
    @Test func unreadableEventsAreCountedByTheirRelation() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let bob = try UserId("@bob:fabric.test")
        var session = try Megolm.newOutbound()
        let plain = try await unit.events(
            ["$plain:fabric.test", "$thread:fabric.test", "$reaction:fabric.test", "$edit:fabric.test", "$reference:fabric.test"], from: bob,
            session: &session)
        let target = try EventId("$root:fabric.test")
        let relations: [RelatesToContent?] = [
            nil, RelatesToContent(relationType: .thread, eventId: target), RelatesToContent(relationType: .annotation, eventId: target, key: "+1"),
            RelatesToContent(relationType: .replace, eventId: target), RelatesToContent(relationType: .reference, eventId: target),
        ]
        let refs = zip(plain, relations).map { ref, relation in
            EncryptedEventRef(
                nid: ref.nid, id: ref.id, sender: ref.sender, originServerTimestamp: ref.originServerTimestamp,
                content: EncryptedEventContent(payload: ref.content.payload, relatesTo: relation))
        }

        // Act
        let summary = try await unit.decrypt(refs)

        // Assert
        #expect(summary.undecryptableRelations == [.none: 1, .thread: 1, .reaction: 1, .edit: 1, .reference: 1])
        #expect(summary.description.hasSuffix("by relation [edit: 1, none: 1, reaction: 1, reference: 1, thread: 1]"), "\(summary.description)")
    }

    /// Two messages wait for one session; DC no longer holds the second when the key arrives. The first decrypts, and the
    /// second, which the held key should have opened, is counted as not applied.
    @Test func aWaitingEventTheArrivedKeyDidNotOpenIsCounted() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let bob = try UserId("@bob:fabric.test")
        let initial = try Megolm.newOutbound()
        var session = initial
        let refs = try await unit.events(["$kept:fabric.test", "$gone:fabric.test"], from: bob, session: &session)
        _ = try await unit.decrypt(refs)
        unit.events.remove(refs[1].nid)

        // Act
        let delivery = try await unit.deliver(initial, creator: try UnitCreator.of(bob), provenance: .backup(try BackupVersion("1")))

        // Assert
        #expect(delivery.lateKeys.decrypted == 1)
        #expect(delivery.lateKeys.unapplied == 1, "\(delivery.lateKeys)")
    }
}
