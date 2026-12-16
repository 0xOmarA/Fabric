import AppKit
import FabricAPI
import FabricAccount
@testable import FabricAppRole
import FabricCore
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// A space's Add Conversations page shows only its own read (the once-and-order audit's T-13), and says when the
/// account's conversations could not be read rather than that every one is already in the space (Y-40).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AddConversationsPageCompositionTests {
    /// A page left and opened again reads again: the first page's read, which read Room 1 as addable before Room 1 was
    /// placed from the newer page, lands last and shows nothing; the newer page still lists nothing to add.
    @Test func anOlderPagesReadDoesNotListAPlacedConversationAgain() async throws {
        // Arrange
        let open = try await DetailsActionsCompositionTests.editableSpace()
        let window = open.window
        let sheet = try await open.spaceDetails(DetailsActionsCompositionTests.space)
        let rows = { DetailsActionsCompositionTests.conversations(in: window.details.sheet?.pages.last?.cards?.cards ?? []) }
        let gate = HeldGate()
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        var reads = 0
        var heldEnded = false
        window.details.addableRead = {
            reads += 1
            guard reads == 1 else {
                return
            }
            await gate.pass()
            heldEnded = true
        }
        sheet.handle(.addConversations)
        await open.scene.settle { gate.waiting == 1 }
        sheet.pop()

        // Act
        sheet.handle(.addConversations)
        await open.scene.settle { !rows().isEmpty }
        let offered = rows()
        sheet.handle(.addConversation(open.rooms[1]))
        await open.scene.settle { rows().isEmpty }
        gate.release()
        await open.scene.settle { heldEnded }
        _ = await open.scene.rest()
        let after = rows()
        await open.close()

        // Assert
        #expect(offered == [.addConversation(open.rooms[1])])
        #expect(after.isEmpty, "the older page's read listed a placed conversation again: \(after)")
    }

    /// Conversations that could not be read are said to be unreadable, never that every one is already in the space.
    @Test func anUnreadableListSaysSoAndNotThatAllAreInTheSpace() {
        // Arrange
        let unreadable: [DetailsConversationEntry]? = nil

        // Act
        let cards = DetailsPlan.addConversationsCards(unreadable)
        let none = DetailsPlan.addConversationsCards([])

        // Assert
        #expect(cards == [DetailsCard(rows: [.note(L10n.detailsAddConversationsUnreadable())])])
        #expect(none == [DetailsCard(rows: [.note(L10n.detailsAddConversationsNone())])])
    }
}
