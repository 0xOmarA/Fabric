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

/// Show Details over a conversation whose details this Mac cannot read says so (the once-and-order audit's Y-39): the
/// opening ended and nothing was said, so the click on the header did nothing a person could see.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct DetailsUnreadableCompositionTests {
    /// The store's read of the details fails: no details open, the opening ends, and the window says the details could
    /// not be read.
    @Test func detailsThatCannotBeReadAreSaidSo() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        open.window.details.factsRead = { _ in nil }
        let before = open.scene.prompts.informations.count

        // Act
        open.window.openConversationDetails()
        await open.scene.settle { open.scene.prompts.informations.count > before }
        let said = Array(open.scene.prompts.informations.dropFirst(before))
        let sheet = open.window.details.sheet
        let opening = open.window.details.opening
        await open.close()

        // Assert
        #expect(said == [L10n.detailsUnreadable()])
        #expect(sheet == nil)
        #expect(opening == nil)
    }
}
