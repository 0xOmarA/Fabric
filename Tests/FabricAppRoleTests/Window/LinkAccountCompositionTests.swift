import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// A link opens in the account that is in its conversation (the link-path review of 2026-11-17, finding 3): the Mac's
/// stores decide, never only the account the window shows. Pressed in the window, a link to a conversation only the
/// second signed-in account is in opens there with no question; from another app, a conversation both accounts are in
/// asks which, and one neither is in asks which account looks it up, Cancel asking nobody. IDs are made up on
/// fabric.test; the server links name is watcher.example.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct LinkAccountCompositionTests {
    /// A conversation both accounts are in, which publishes `#shared:watcher.example`.
    static let shared = try! RoomId("!shared:fabric.test")

    /// Two accounts signed in, the first shown: the second is in `WindowAccountSwitchTests.others`, both are in `shared`.
    static func launch() async throws -> OpenWindow {
        try await OpenWindow.launch(rooms: 2) { scene, first in
            let second = try await scene.signInSecondAccount(token: AppScene.accessToken)
            let others = WindowAccountSwitchTests.others.enumerated().map { SceneRoom(room: $0.element, name: "Other \($0.offset)") }
            let shared = SceneRoom(room: Self.shared, name: "Shared", state: [LinkAskFirstCompositionTests.alias("#shared:watcher.example")])
            try await scene.join(others + [shared], in: second.key)
            try await scene.join([shared], in: first.key)
        }
    }

    /// The signed-in accounts as the questions name them, the shown one first: by user ID, with the device where two
    /// are the same person (the scene's second account is the same user on its own device).
    static func users(_ open: OpenWindow) -> [String] {
        let users = open.window.signedInAccounts.map(\.userId.rawValue)
        return zip(users, open.window.signedInAccounts).map { user, account in
            users.count { $0 == user } > 1 ? "\(user) (\(account.deviceId.rawValue))" : user
        }
    }

    @Test func aLinkToAConversationOnlyTheOtherAccountIsInOpensThereWithoutAQuestion() async throws {
        // Arrange
        let open = try await Self.launch()
        let window = open.window
        let second = AppScene.secondAccount
        let other = WindowAccountSwitchTests.others[1]
        let before = open.scene.transport.paths.count

        // Act
        window.pane.navigate(DestinationParser.resolve("matrix:roomid/other1:fabric.test", in: open.account.key))
        await open.scene.settle { window.session?.surface.key == second && window.session?.shownRoom == other }
        let shown = (window.session?.surface.key, window.session?.shownRoom)
        let paths = open.scene.transport.paths.dropFirst(before)
        await open.close()

        // Assert
        #expect(shown.0 == second)
        #expect(shown.1 == other)
        #expect(open.scene.prompts.confirmations.isEmpty)
        #expect(open.scene.prompts.optionQuestions.isEmpty)
        #expect(window.statistics.linksOpenedInAnotherAccount == 1)
        #expect(LinkAskFirstCompositionTests.asked(paths).isEmpty)
    }

    @Test func aLinkFromOutsideToAConversationBothAccountsAreInAsksWhichAndOpensInTheOnePicked() async throws {
        // Arrange
        let open = try await Self.launch()
        let window = open.window
        let users = Self.users(open)
        open.scene.prompts.optionChoice = users.last
        let before = open.scene.transport.paths.count

        // Act
        await LinkAskFirstCompositionTests.fromOutside(["matrix:r/shared:watcher.example"], in: open)
        await open.scene.settle { window.session?.surface.key == AppScene.secondAccount && window.session?.shownRoom == Self.shared }
        let asked = open.scene.prompts.optionQuestions
        let paths = open.scene.transport.paths.dropFirst(before)
        await open.close()

        // Assert
        #expect(users.count == 2)
        #expect(asked.map(\.question.message) == ["Open this link in which account?"])
        #expect(asked.first?.options == users)
        #expect(asked.first?.question.detail.contains("This link was opened from outside Fabric: #shared:watcher.example") == true)
        #expect(LinkAskFirstCompositionTests.asked(paths).isEmpty)
    }

    @Test func aLinkFromOutsideThatNoAccountHasAsksWhichAccountLooksItUpAndCancelAsksNobody() async throws {
        // Arrange
        let open = try await Self.launch()
        let users = Self.users(open)
        open.scene.prompts.optionChoice = nil
        let before = open.scene.transport.paths.count

        // Act
        await LinkAskFirstCompositionTests.fromOutside(["matrix:r/nowhere:watcher.example"], in: open)
        await open.scene.settle { open.window.statistics.linkLookUpsCancelled == 1 }
        _ = await open.scene.rest()
        let asked = open.scene.prompts.optionQuestions
        let paths = open.scene.transport.paths.dropFirst(before)
        await open.close()

        // Assert
        #expect(asked.map(\.question.message) == [LinkAskFirstCompositionTests.question])
        #expect(asked.first?.options == users)
        #expect(asked.first?.question.defaultButton == .cancel)
        #expect(LinkAskFirstCompositionTests.asked(paths).isEmpty)
    }
}
