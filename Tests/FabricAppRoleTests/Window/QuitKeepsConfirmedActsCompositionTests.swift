import AppKit
import FabricAPI
import FabricAccount
@testable import FabricAppRole
import FabricCore
import FabricTestTime
import FabricJSON
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Testing

/// Quitting cancels the window's work in flight (`AccountUIScope.cancelWorkForQuit`), and never loses an act the person
/// confirmed in the instant before Quit: each act is recorded into the account's queue as a record the quit waits for and
/// never cancels (`AccountUIScope.record(_:then:)`), and only following it to the server's answer is cancelled. Each test
/// confirms one act and quits in the same turn, before any of the app's work ran, and then finds the act in the account's
/// queue: the app launched again on the same data, as the next owner, imports it. The acts: a directory change, a server
/// administration act, a policy server save, an unblock.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct QuitKeepsConfirmedActsCompositionTests {
    /// Launches the app again on `open`'s data, as the next owner of the account, until its store holds an intent of
    /// `kind` (the act imported from the account's inbox, where the quit left it) or the app comes to rest without one,
    /// then quits it; the kinds of the account's intents then.
    static func kinds(afterRelaunching open: OpenWindow, until kind: String) async throws -> [String] {
        let again = await ServerTimeSendCompositionTests.relaunch(open)
        var kinds: [String] = []
        _ = await again.scene.settleEnding(untilAsync: {
            kinds = (try? await again.scene.intentKinds(of: again.account.key)) ?? []
            return kinds.contains(kind)
        })
        _ = await again.scene.quit(again.composition, run: again.run)
        return kinds
    }

    /// Turning the directory switch off and quitting at once leaves the listing change queued.
    @Test func aDirectoryChangeConfirmedBeforeQuitIsQueued() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [DirectorySwitchCompositionTests.levels(#"{"@me:fabric.test":100}"#)]]) {
            scene, _ in
            scene.transport.answer(.get, DirectorySwitchCompositionTests.path, status: 200, body: DirectorySwitchCompositionTests.listed)
        }
        let tab = try await DirectorySwitchCompositionTests.openSettings(of: open)
        await open.scene.settle { DirectorySwitchCompositionTests.box(in: tab) != nil }
        let box = try #require(DirectorySwitchCompositionTests.box(in: tab))

        // Act
        box.performClick(nil)
        let end = await open.scene.quit(open.composition, run: open.run)
        let kinds = try await Self.kinds(afterRelaunching: open, until: RoomAdminKind.id.rawValue)

        // Assert
        #expect(end == .quit)
        #expect(kinds.contains(RoomAdminKind.id.rawValue), "the directory change was lost at quit: \(kinds)")
    }

    /// Unblock and quitting at once leaves the server list's edit queued.
    @Test func anUnblockConfirmedBeforeQuitIsQueued() async throws {
        // Arrange
        let acl = SceneState(type: "m.room.server_acl", content: #"{"allow":["*"],"deny":["bad.example"]}"#)
        let open = try await OpenWindow.launch(
            rooms: 1, messages: 1, state: [0: [ServerACLCardsCompositionTests.levels(#"{"@me:fabric.test":100}"#), acl]])
        let tab = try await ServerACLCardsCompositionTests.openSettings(of: open, until: L10n.roomAdminBlockedServersTitle())
        let card = try #require(ServerACLCardsCompositionTests.card(L10n.roomAdminBlockedServersTitle(), in: tab))
        let unblock = try #require(ServerACLCardsCompositionTests.button(L10n.roomAdminUnblock(), in: card))

        // Act
        unblock.performClick(nil)
        let end = await open.scene.quit(open.composition, run: open.run)
        let kinds = try await Self.kinds(afterRelaunching: open, until: SharedDocumentEditKind<UserDocuments>.id.rawValue)

        // Assert
        #expect(end == .quit)
        #expect(kinds.contains(SharedDocumentEditKind<UserDocuments>.id.rawValue), "the unblock was lost at quit: \(kinds)")
    }

    /// Confirming "Use policy.example as the Policy Server?" and quitting at once leaves the policy event queued.
    @Test func aPolicyServerSaveConfirmedBeforeQuitIsQueued() async throws {
        // Arrange
        let bot = try UserId("@bot:policy.example")
        let joined = SceneState(type: "m.room.member", content: #"{"membership":"join"}"#, sender: bot, stateKey: bot.rawValue)
        let open = try await OpenWindow.launch(
            rooms: 1, messages: 1, state: [0: [ServerACLCardsCompositionTests.levels(#"{"@me:fabric.test":100}"#), joined]]
        ) { scene, account in
            try await scene.recordFacts(versions: ["v1.18"], capabilities: #"{"capabilities":{}}"#, of: account.key)
            scene.transport.answer(.get, "/.well-known/matrix/policy_server", status: 200, body: #"{"public_keys":{"ed25519":"KEY"}}"#)
        }
        let tab = try await ServerACLCardsCompositionTests.openSettings(of: open, until: L10n.roomAdminPolicyTitle())
        let card = try #require(ServerACLCardsCompositionTests.card(L10n.roomAdminPolicyTitle(), in: tab))
        open.scene.prompts.textAnswer = "policy.example"
        open.scene.prompts.holds = true
        ServerACLCardsCompositionTests.button(L10n.roomAdminPolicySet(), in: card)?.performClick(nil)
        await open.scene.settle { open.scene.prompts.held.contains { $0.isOpen } }
        let question = try #require(open.scene.prompts.held.last { $0.isOpen })

        // Act
        question.answer(.confirmed)
        let end = await open.scene.quit(open.composition, run: open.run)
        let kinds = try await Self.kinds(afterRelaunching: open, until: SetStateKind.id.rawValue)

        // Assert
        #expect(end == .quit)
        #expect(kinds.contains(SetStateKind.id.rawValue), "the policy server save was lost at quit: \(kinds)")
    }

    /// Confirming Suspend Account and quitting at once leaves the administration act in the account's owner.
    @Test func aServerAdministrationActConfirmedBeforeQuitIsRecorded() async throws {
        // Arrange
        let open = try await ServerAdministrationCompositionTests.launch()
        let sheet = try await ServerAdministrationCompositionTests.openAdministration(of: open)
        let box = try #require(ServerAdministrationCompositionTests.box(L10n.serverAdminSuspend(), in: sheet))

        // Act
        box.performClick(nil)
        let end = await open.scene.quit(open.composition, run: open.run)
        let kinds = try await Self.kinds(afterRelaunching: open, until: AccountOperationKind<AdminModerationOperation>.id.rawValue)

        // Assert
        #expect(end == .quit)
        #expect(open.scene.prompts.confirmations.count == 1)
        #expect(kinds.contains(AccountOperationKind<AdminModerationOperation>.id.rawValue), "the suspension was lost at quit: \(kinds)")
    }
    /// The order forced, which the tests above cannot force (their record starts before the quit's own work does): a
    /// record still being made when the quit cancels the window's work is not cancelled with it, the quit's wait for
    /// records waits until it is made, and its follow runs after.
    @Test func aRecordStillBeingMadeIsNotCancelledByTheQuit() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        let ui = open.session.ui
        let gate = RecordGate()
        ui.record({
            await gate.wait()
            return Task.isCancelled
        }) { _, cancelled in
            gate.cancelledInside = cancelled
        }
        await open.scene.settle { gate.waiting }

        // Act
        ui.cancelWorkForQuit()
        let waits = Task { @MainActor in
            await ui.recordsSettled()
            gate.settled = true
        }
        await Task.yield()
        let settledWhileHeld = gate.settled
        gate.release()
        await waits.value
        await open.scene.settle { gate.cancelledInside != nil }
        let cancelledInside = gate.cancelledInside
        await open.close()

        // Assert
        #expect(!settledWhileHeld, "the quit's wait for records ended while a record was still being made")
        #expect(cancelledInside == false, "the quit cancelled a record still being made")
    }

    /// A record that cannot be made (here it does not end for a minute of the app's clock: a locked store, a full disk)
    /// does not hold Quit up: the quit ends at its bound (`AppComposition.quitRecordBound`), before the record ends.
    @Test func aRecordThatDoesNotEndDoesNotHoldQuitUp() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        let gate = RecordGate()
        let clock = OpenedClock.continuous(of: open.scene.time.timeSource)
        open.session.ui.record({
            try? await clock.sleep(for: .seconds(60))
            if !Task.isCancelled {
                gate.settled = true
            }
            return true
        }) { (_: AccountUIScope, _: Bool) in }
        await open.scene.settle { open.session.ui.recordsInProgress == 1 }
        let started = open.scene.time.continuous.now.offset

        // Act
        let end = await open.scene.quit(open.composition, run: open.run)
        let took = open.scene.time.continuous.now.offset - started
        let recordEnded = gate.settled

        // Assert
        #expect(end == .quit)
        #expect(!recordEnded, "the quit waited for a record that does not end")
        #expect(took < .seconds(60), "the quit took \(took)")
    }

    /// Quit chosen while a confirmed act is still being saved: the interface counts it and asks first, "Quit Fabric?",
    /// saying it may be lost and not sent, with Quit Anyway; nothing is counted once the record is made.
    @Test func quittingOverAnActStillBeingSavedAsksFirst() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        let gate = RecordGate()
        open.session.ui.record({
            await gate.wait()
            return true
        }) { (_: AccountUIScope, _: Bool) in }
        await open.scene.settle { gate.waiting }

        // Act
        let whileSaving = open.composition.confirmedActsBeingSaved()
        var answered: Bool?
        open.scene.prompts.confirmation = .cancelled
        open.composition.askToQuitLosingActs { answered = $0 }
        let asked = open.scene.prompts.confirmations.last
        gate.release()
        await open.scene.settle { open.composition.confirmedActsBeingSaved() == 0 }
        let afterwards = open.composition.confirmedActsBeingSaved()
        await open.close()

        // Assert
        #expect(whileSaving == 1)
        #expect(asked?.message == "Quit Fabric?")
        #expect(asked?.detail == AppCopy.quitLosesConfirmedAct)
        #expect(asked?.confirmTitle == AppCopy.quitAnyway)
        #expect(answered == false)
        #expect(afterwards == 0)
    }

    /// The question's Quit Anyway, on Fabric's own prompt sheet, refuses a click that only brings Fabric forward from
    /// another app; Cancel takes it.
    @Test func quitAnywayRefusesTheFirstClick() {
        // Arrange
        let sheet = SheetPrompts.sheet(asking: AppComposition.quitLosingActsQuestion)

        // Act
        let buttons = MemberMenuCompositionTests.descendants(of: sheet.view).compactMap { $0 as? NSButton }
        let quit = buttons.first { $0.title == AppCopy.quitAnyway }
        let cancel = buttons.first { $0.title == AppCopy.cancel }

        // Assert
        #expect(quit?.acceptsFirstMouse(for: nil) == false, "Quit Anyway acted on a click that only brings Fabric forward")
        #expect(cancel?.acceptsFirstMouse(for: nil) == true)
    }
}

/// Holds a record open until the test releases it, and keeps what the record and its follow saw.
@MainActor
final class RecordGate {
    /// The held record's resumption.
    private var continuation: CheckedContinuation<Void, Never>?
    /// Whether the record waits.
    private(set) var waiting = false
    /// Whether the record was cancelled when it was released, as its follow heard.
    var cancelledInside: Bool?
    /// Whether the wait for records ended.
    var settled = false

    /// Waits until released.
    func wait() async {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            waiting = true
        }
    }

    /// Lets the record go on.
    func release() {
        continuation?.resume()
        continuation = nil
    }
}
