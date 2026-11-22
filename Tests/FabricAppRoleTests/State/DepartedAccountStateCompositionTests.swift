import FabricAccount
import FabricAppRole
import FabricCore
import FabricRichText
import FabricUI
import FabricTestScratchTesting
import Testing

/// Nothing of an account that left stays in `ui.sqlite`: its drafts (whose rows name their rooms in clear) and the last
/// selection, when it was one of its rooms, go when the window hears it leave, and at the next launch when it left while
/// the app was closed (the background part finished its sign-out).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct DepartedAccountStateCompositionTests {
    /// The room of a draft and of the selection.
    static let room = try! RoomId("!departed-room:fabric.test")

    /// An account that left while the app was closed (no registry row) left a draft and the last selection behind: the
    /// launch removes both, and keeps the signed-in account's draft.
    /// The live account's first Home visit may select its newest conversation (A61); the departed account's selection
    /// is gone.
    @Test func theLaunchForgetsTheUIStateOfAnAccountThatLeftWhileClosed() async throws {
        // Arrange
        let departed = try AccountKey("d0d0d0d0d0d0d0d0d0d0d0d0d0d0d0d0")
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            let state = try await UIStateFile.open(scene.paths)
            let drafts = DraftStore(database: state.database, keys: DraftSealingKeys { _ in FixedSealing() })
            let document = RichContent.document(html: "unsent")
            try await drafts.save(document, for: DraftKey(account: departed, room: Self.room, thread: .main))
            try await drafts.save(document, for: DraftKey(account: account.key, room: Self.room, thread: .main))
            try await scene.select(Self.room, of: departed)
        }
        let process = try #require(open.composition.process)
        let selection = SelectionStore(database: process.uiState.database)

        // Act
        await open.scene.settle(untilAsync: {
            let accounts = try? await process.drafts.accountsWithDrafts()
            let selected = try? await selection.selection()
            let forgotten = if case .room(let account, _)? = selected { account != departed } else { selected != nil }
            return accounts == [open.account.key] && forgotten
        })
        let accounts = try await process.drafts.accountsWithDrafts()
        await open.close()

        // Assert
        #expect(accounts == [open.account.key])
    }

    /// The second account leaves while the app runs (retired): its draft goes from `ui.sqlite` once the window heard it
    /// leave, and the first account's stays.
    @Test func anAccountThatLeavesTakesItsDraftsWithIt() async throws {
        // Arrange
        let open = try await WindowAccountSwitchTests.launch { scene, second in
            let state = try await UIStateFile.open(scene.paths)
            let drafts = DraftStore(database: state.database, keys: DraftSealingKeys { _ in FixedSealing() })
            try await drafts.save(RichContent.document(html: "unsent"), for: DraftKey(account: second.key, room: Self.room, thread: .main))
        }
        let process = try #require(open.composition.process)
        try await process.drafts.save(
            RichContent.document(html: "kept"), for: DraftKey(account: open.account.key, room: open.rooms[0], thread: .main))
        let before = try await process.drafts.accountsWithDrafts()

        // Act
        try await SignedOutAccountCompositionTests.retireTheSecondAccount(in: open)
        await open.scene.settle(untilAsync: { (try? await process.drafts.accountsWithDrafts()) == [open.account.key] })
        let after = try await process.drafts.accountsWithDrafts()
        await open.close()

        // Assert
        #expect(before == [open.account.key, AppScene.secondAccount])
        #expect(after == [open.account.key])
    }
}
