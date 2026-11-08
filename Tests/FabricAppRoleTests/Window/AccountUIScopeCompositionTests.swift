import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricVoIP
import Foundation
import Testing
@testable import FabricPresentation

/// Everything the window shows or asks for an account belongs to that account's UI scope (`AccountUIScope`, DESIGN.md
/// 3.19), through the production composition: when the account leaves, every window, sheet, alert, question and
/// presentation still on its way goes or is refused at once, and the account that stays keeps all of its own. The oracles
/// are the scopes' registrations and refusals, the window's sheets and windows, the viewers' and call surfaces' counts
/// and the prompts the scene holds open.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AccountUIScopeCompositionTests {
    /// The second account's space, which Space Details shows.
    static let space = try! RoomId("!space-two:fabric.test")

    /// With the first account (B) and the second (A) signed in, A shows one of every kind of account UI: a View Source
    /// window and a View Source read still in flight, Join Room's form, a verification window, Space Details, a
    /// re-authentication still being prepared, Send Anyway's warning about a verified person, a Quick Look window and a
    /// call window, while B keeps its own View Source window, Quick Look window and Send Anyway warning. A is removed while
    /// the window shows it: every one of A's goes (the late read and the late re-authentication show nothing), the window
    /// moves on to B, and none of B's closes.
    @Test func everyKindOfAccountUIOfALeavingAccountGoesAndTheOtherAccountsStays() async throws {
        // Arrange
        let others = WindowAccountSwitchTests.others
        let kept = SignedOutAccountCompositionTests.image("$kept:fabric.test", media: "kept", in: try RoomId("!room0:fabric.test"))
        let open = try await OpenWindow.launch(rooms: 2, messages: 1, extra: [kept]) { scene, _ in
            let second = try await scene.signInSecondAccount()
            try await scene.join(
                others.enumerated().map { SceneRoom(room: $0.element, name: "Other \($0.offset)") }
                    + [SceneRoom(room: Self.space, name: "Second Space", children: [others[0]])], in: second.key)
            try await scene.sync(
                [
                    .text("$a-text:fabric.test", in: others[0], body: "for the second account", at: 1_700_000_200_000),
                    SignedOutAccountCompositionTests.image("$a-image:fabric.test", media: "shown", in: others[0]),
                ], in: second.key)
            try await VerificationCompositionTests.placeRequest(in: scene, account: second)
            SignedOutAccountCompositionTests.answerDownloads(of: "kept", on: scene.transport)
            SignedOutAccountCompositionTests.answerDownloads(of: "shown", on: scene.transport)
        }
        let window = open.window
        let prompts = open.scene.prompts
        prompts.holds = true
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        let first = open.session
        let firstKey = TimelineKey(account: open.account.key, room: open.rooms[0], thread: .main)
        try await SignedOutAccountCompositionTests.showSource(in: open.rooms[0], of: open.account.key, open: open)
        window.pane.openRow(try SignedOutAccountCompositionTests.mediaRow("$kept:fabric.test", in: window), in: firstKey)
        await open.scene.settle { window.statistics.mediaFilesOpened == 1 }
        window.pane.perform(.sendAnyway, on: try Self.heldRow("first-held", naming: "Bo"), in: firstKey)

        window.navigate(to: .room(AppScene.secondAccount, .room(others[0]), via: []))
        await open.scene.settle {
            window.session?.surface.key == AppScene.secondAccount && SignedOutAccountCompositionTests.shownMediaRow("$a-image:fabric.test", in: window) != nil
        }
        let second = try #require(window.session)
        let secondKey = TimelineKey(account: AppScene.secondAccount, room: others[0], thread: .main)
        await open.scene.settle { window.verificationSheet.model != nil }
        await Self.waitUntilOwned(AppScene.secondAccount, in: open)
        await open.scene.settle { second.callPeer == .known(others[0], .user(AppScene.alice)) && window.conversation != .none }
        window.perform(.startVoiceCall)
        try await open.scene.waitForIntent("sync.sendRoomEvent", of: AppScene.secondAccount, feed: second.surface.feed)
        await open.scene.settle { second.calls.live[others[0]] != nil && second.calls.coordinator.windowRooms == [others[0]] }
        let message = try #require(window.timeline.displayed.first { if case .message = $0.content { true } else { false } })
        let shown = window.sources.count
        window.pane.perform(.viewSource, on: message, in: secondKey)
        await open.scene.settle { window.sources.count == shown + 1 }
        let sourceGate = HeldGate()
        window.sourceRead = { actions, event in
            await sourceGate.pass()
            return await actions.source(of: event)
        }
        window.pane.perform(.viewSource, on: message, in: secondKey)
        await open.scene.settle { sourceGate.waiting == 1 }
        window.pane.openRow(try SignedOutAccountCompositionTests.mediaRow("$a-image:fabric.test", in: window), in: secondKey)
        await open.scene.settle { window.statistics.mediaFilesOpened == 2 }
        window.pane.perform(.sendAnyway, on: try Self.heldRow("second-held", naming: "Ava"), in: secondKey)
        open.scene.transport.answer(.get, "/_matrix/client/v3/publicRooms", status: 200, body: #"{"chunk":[]}"#)
        window.perform(.joinRoom)
        let reauthenticationGate = HeldGate()
        window.reauthenticationPreparation = { _, _ in
            await reauthenticationGate.pass()
            return .notNeeded
        }
        window.presentReauthentication()
        await open.scene.settle { reauthenticationGate.waiting == 1 }
        window.showSpaceDetails(Self.space)
        await open.scene.settle { window.details.form == .sheet }
        let before = (
            second.ui.presented, first.ui.presented, window.sources.map(\.account), window.form?.account, window.details.account,
            window.statistics.sourcesShown, second.ui.inFlight
        )

        // Act
        try await SignedOutAccountCompositionTests.retireTheSecondAccount(in: open)
        await open.scene.settle { window.session?.surface.key == open.account.key }
        sourceGate.release()
        reauthenticationGate.release()
        await open.commandsSettled()
        await open.scene.settle(untilAsync: { await second.calls.registry.sessions().isEmpty })
        let after = (
            second.ui.presented, second.ui.isLive, second.ui.inFlight, Set(second.ui.refusals), first.ui.presented, window.sources.map(\.account),
            window.statistics.sourcesShown
        )
        let sheets = (window.form == nil, window.verificationSheet.model == nil, window.details.form, window.details.account)
        let questions = (prompts.open(Self.question("Ava")).count, prompts.open(Self.question("Bo")).count)
        let viewers = (second.viewing.quickLookWindows, first.viewing.quickLookWindows)
        let calls = (second.calls.coordinator.isShutDown, second.calls.coordinator.windowRooms, first.calls.coordinator.isShutDown)
        let said = prompts.informations
        await open.close()

        // Assert
        #expect(Set(before.0) == [.mediaViewers, .callSurfaces, .composerSuggestions, .sourceWindow, .verification, .question, .form, .detailsSheet])
        #expect(before.6 == 2)
        #expect(Set(before.1) == [.mediaViewers, .callSurfaces, .composerSuggestions, .sourceWindow, .question])
        #expect(before.2 == [open.account.key, AppScene.secondAccount])
        #expect(before.3 == AppScene.secondAccount)
        #expect(before.4 == AppScene.secondAccount)
        #expect(after.0.isEmpty)
        #expect(after.1 == false)
        #expect(after.2 == 0)
        #expect(after.3 == [.sourceWindow, .message])
        #expect(Set(after.4) == Set(before.1))
        #expect(after.5 == [open.account.key])
        #expect(after.6 == before.5)
        #expect(sheets.0)
        #expect(sheets.1)
        #expect(sheets.2 == DetailsForm.none)
        #expect(sheets.3 == nil)
        #expect(questions.0 == 0)
        #expect(questions.1 == 1)
        #expect(viewers.0 == 0)
        #expect(viewers.1 == 1)
        #expect(calls.0)
        #expect(calls.1.isEmpty)
        #expect(calls.2 == false)
        #expect(!said.contains(AppCopy.reauthenticationNotNeeded))
    }

    /// Two accounts in one room: switching accounts through the account menu from the second account's room to the first
    /// account, which shows its own copy of it (the same room ID), closes the second account's details sheet, since it
    /// shows that account's notification level, star and settings, never the first's.
    @Test func anotherAccountsDetailsOfTheSameRoomCloseWhenTheWindowSwitches() async throws {
        // Arrange
        let room = try RoomId("!room0:fabric.test")
        let open = try await OpenWindow.launch(rooms: 2, messages: 1) { scene, _ in
            let second = try await scene.signInSecondAccount()
            try await scene.join([SceneRoom(room: room, name: "Room 0")], in: second.key)
            try await scene.sync([.text("$shared:fabric.test", in: room, body: "the second account's copy", at: 1_700_000_200_000)], in: second.key)
        }
        let window = open.window
        try await open.showRoomWithRows(room)
        window.navigate(to: .room(AppScene.secondAccount, .room(room), via: []))
        await open.scene.settle { window.session?.surface.key == AppScene.secondAccount && window.conversation != .none }
        window.openConversationDetails()
        await open.scene.settle { window.details.form == .sheet }
        let opened = (window.details.account, window.details.room)

        // Act
        try await WindowAccountSwitchTests.choose(open.account.key, in: open)
        await open.scene.settle { window.session?.surface.key == open.account.key && window.session?.shownRoom == room }
        await open.commandsSettled()
        let after = (window.details.form, window.details.account)
        await open.close()

        // Assert
        #expect(opened.0 == AppScene.secondAccount)
        #expect(opened.1 == room)
        #expect(after.0 == DetailsForm.none)
        #expect(after.1 == nil)
    }

    /// Two navigations to the second account at once each open its surface; the one whose surface opened second finds
    /// the first one's session kept and closes its own surface, so the account has one surface, one session and one set
    /// of helpers, and both navigations show that session.
    @Test func twoConcurrentOpensOfOneAccountKeepOneSurface() async throws {
        // Arrange
        let open = try await WindowAccountSwitchTests.launch()
        let window = open.window
        let census = try #require(open.composition.process?.environment.resources)
        let surfaces = census.counter(AccountSurface.liveSurfaces)
        let helpers = census.counter(AppComposition.liveHelpers)
        let gate = HeldGate()
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        let opened = SurfaceOpens()
        open.composition.surfaceOpened = { account in
            guard account == AppScene.secondAccount else {
                return
            }
            opened.count += 1
            if opened.count == 1 {
                await gate.pass()
            }
        }

        // Act
        window.navigate(to: .room(AppScene.secondAccount, .room(WindowAccountSwitchTests.others[0]), via: []))
        await open.scene.settle { gate.waiting == 1 }
        window.navigate(to: .room(AppScene.secondAccount, .room(WindowAccountSwitchTests.others[1]), via: []))
        await open.scene.settle { opened.count == 2 && window.session?.surface.key == AppScene.secondAccount }
        let kept = try #require(window.session)
        gate.release()
        await open.commandsSettled()
        await open.scene.settle { surfaces.current == 2 && helpers.current == 2 }
        let after = (
            surfaces.current, helpers.current, surfaces.imbalances + helpers.imbalances, window.openedSessions().filter { $0.surface.key == AppScene.secondAccount }.count,
            window.session === kept
        )
        await open.close()

        // Assert
        #expect(after.0 == 2)
        #expect(after.1 == 2)
        #expect(after.2 == 0)
        #expect(after.3 == 1)
        #expect(after.4)
    }

    /// The question Send Anyway asks about `name`, a verified person whose identity changed.
    static func question(_ name: String) -> String {
        MainWindowController.verifiedChangeQuestion([UserText(name)])
    }

    /// A message `transaction` the trust policy holds back for Alice, named `name` and verified, as its row shows it.
    static func heldRow(_ transaction: String, naming name: String) throws -> TimelineItem {
        let id = try TransactionId(transaction)
        var echo = OutgoingEchoItem(transaction: id, kind: .message, body: UserText("held"), phase: .blocked(.trustPolicy), queue: .waiting)
        echo.heldPeople = [HeldPerson(user: AppScene.alice, name: UserText(name), verified: true)]
        echo.heldBy = [UserText(name)]
        return TimelineItem(id: .item(.outgoing(id)), content: .outgoing(echo))
    }

    /// Waits until this process owns `account`.
    static func waitUntilOwned(_ account: AccountKey, in open: OpenWindow) async {
        guard let coordinator = open.composition.process?.runtime.coordinator else {
            Issue.record("the composition has no process")
            return
        }
        await open.scene.settle(untilAsync: { await coordinator.runtime(of: account) != nil })
    }
}

/// How many times the second account's surface opened.
@MainActor
private final class SurfaceOpens {
    /// The count.
    var count = 0
}
