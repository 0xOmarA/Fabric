import FabricAPI
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStore
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Testing

/// C-244: a conversation whose latest message waits behind one of its messages that the server refused says so on its
/// sidebar row, as its transcript does, and keeps the row's not-delivered mark for the refused one.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct WaitingBehindNotSentRowCompositionTests {
    /// The server refuses the first message (403); the second waits behind it: the row's second line reads "Waiting · A
    /// message above wasn't sent", never the waiting message's own words as if it were sent, with the not-delivered mark.
    @Test func aSendWaitingBehindARefusedOneSaysSoOnItsRow() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let room = AccountRestrictionCompositionTests.refusedRoom
        open.scene.transport.answer(
            .put, pathPrefix: AccountRestrictionCompositionTests.sendPrefix(room), status: 403,
            body: #"{"errcode":"M_FORBIDDEN","error":"You are not allowed to do that here."}"#)
        let list = open.session.list
        let row = { list.displayed.first { $0.id == room } }

        // Act
        _ = try await open.session.surface.sends.submit(AccountRestrictionCompositionTests.message("A first message the server refuses.", in: room), origin: .ui)
        await open.scene.settle { row()?.sendQueue == .failed }
        _ = try await open.session.surface.sends.submit(AccountRestrictionCompositionTests.message("A second message waiting behind it.", in: room), origin: .ui)
        await open.scene.settle {
            if case .waitingBehindNotSent = row()?.preview { return true }
            return false
        }
        let shown = try #require(row())
        let words = RoomListText.preview(shown.preview)
        await open.close()

        // Assert
        #expect(words == L10n.roomPreviewWaitingBehindNotSent(), "\(shown.preview)")
        #expect(shown.sendQueue == .failed, "the row keeps the not-delivered mark of the refused message")
    }
}
