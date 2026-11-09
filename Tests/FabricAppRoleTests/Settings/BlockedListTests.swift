import FabricAppRole
import FabricUI
import Testing

/// The Blocked people card's bookkeeping (3.24.6): reads that finish out of order, and the blocks and unblocks the
/// card shows before a read echoes them.
@Suite
struct BlockedListTests {
    /// Two reads finish out of order: the newer read's list stays, and the older read's answer, or its failure, never
    /// replaces it (a person just unblocked never comes back, a block never disappears).
    @Test func anOlderReadNeverReplacesANewerOne() {
        // Arrange
        var list = BlockedList()
        let older = list.beginRead()
        let newer = list.beginRead()

        // Act
        let tookNewer = list.finish(newer, with: ["@ben:example.org"])
        let tookOlder = list.finish(older, with: ["@ben:example.org", "@cleo:example.org"])
        let tookOlderFailure = list.fail(older)

        // Assert
        #expect(tookNewer && !tookOlder && !tookOlderFailure)
        #expect(list.card == .listed([BlockedPerson(userId: "@ben:example.org", name: nil)]))
    }

    /// An unblock hides the person at once and a recorded block shows them at once, until a read echoes each; a read
    /// that still lists the unblocked person (the edit not echoed yet) keeps them hidden, and a failed unblock shows
    /// them again.
    @Test func blocksAndUnblocksShowBeforeTheReadEchoesThem() {
        // Arrange
        var list = BlockedList()
        _ = list.finish(list.beginRead(), with: ["@ben:example.org"])

        // Act
        list.unblockRecorded("@ben:example.org")
        list.blockRecorded("@cleo:example.org")
        let beforeEcho = list.card
        _ = list.finish(list.beginRead(), with: ["@ben:example.org"])
        let notEchoedYet = list.card
        _ = list.finish(list.beginRead(), with: ["@cleo:example.org"])
        let echoed = list.card
        let pending = (list.unblocking, list.blocking)
        list.unblockRecorded("@cleo:example.org")
        list.unblockFailed("@cleo:example.org")
        let afterFailure = list.card

        // Assert
        #expect(beforeEcho == .listed([BlockedPerson(userId: "@cleo:example.org", name: nil)]))
        #expect(notEchoedYet == .listed([BlockedPerson(userId: "@cleo:example.org", name: nil)]))
        #expect(echoed == .listed([BlockedPerson(userId: "@cleo:example.org", name: nil)]))
        #expect(pending.0.isEmpty && pending.1.isEmpty)
        #expect(afterFailure == .listed([BlockedPerson(userId: "@cleo:example.org", name: nil)]))
    }

    /// A first read that fails says so; a failure after a list was read keeps the list.
    @Test func onlyAFirstReadsFailureShows() {
        // Arrange
        var first = BlockedList()
        var later = BlockedList()
        _ = later.finish(later.beginRead(), with: ["@ben:example.org"])

        // Act
        _ = first.fail(first.beginRead())
        _ = later.fail(later.beginRead())

        // Assert
        #expect(first.card == .failed)
        #expect(later.card == .listed([BlockedPerson(userId: "@ben:example.org", name: nil)]))
    }
}
