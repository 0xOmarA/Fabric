import AppKit
import FabricAPI
@testable import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Testing

/// New Message for a suspended account (DESIGN 3.17.1, 3.20.5), through the window's composition with the account's
/// runtime: the server refused a send with `403 M_USER_SUSPENDED`, the account is suspended, and New Message to someone
/// the account has no chat with says it cannot start a conversation and offers no composer for one, recording nothing.
@MainActor
@Suite(.scratchDirectory)
struct NewMessageRestrictionCompositionTests {
    /// Someone the account shares no room with.
    nonisolated private static let ava = try! UserId("@ava:fabric.test")

    /// The suspended account's New Message to Ava: the line under the To row names the suspension and the account's
    /// server, no composer for a new chat shows, and no `sync.openDM` is recorded.
    @Test func suspendedAccountsNewMessageSaysSoAndOffersNoNewConversation() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let room = AccountRestrictionCompositionTests.refusedRoom
        open.scene.transport.answer(
            .put, pathPrefix: AccountRestrictionCompositionTests.sendPrefix(room), status: 403, body: AccountRestrictionCompositionTests.suspendedBody)
        _ = try await open.session.surface.sends.submit(AccountRestrictionCompositionTests.message("refused", in: room), origin: .ui)
        let health = open.session.health
        await open.scene.settle { health.selection == .banner(.session(.restricted(.suspended))) }

        // Act
        open.window.showNewMessage(to: [Self.ava], in: open.session)
        await open.scene.settle { open.window.newMessage?.pane.people == [Self.ava] }
        await open.commandsSettled()
        let line = open.window.newMessage?.pane.notice.stringValue
        let composer = open.window.pane.newConversationComposer
        let kinds = try await open.scene.intentKinds(of: open.account.key)
        await open.close()

        // Assert
        #expect(line == L10n.newMessageSuspendedLine(server: "fabric.test"))
        #expect(composer == nil)
        #expect(!kinds.contains("sync.openDM"))
    }
}
