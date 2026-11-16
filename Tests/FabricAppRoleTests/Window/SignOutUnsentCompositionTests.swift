import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Testing

/// Sign Out… of an account whose messages have not all reached the server (H-2): signing out discards the send queue,
/// so the question says how many, from the queue's own count read as the question is shown, and reads the count again
/// at the press. A send that completes while the question is open is not among what the sign-out discards, and a send
/// added meanwhile has the question asked again with the larger count. The window's queue sends over the scripted wire,
/// whose refusals leave messages unsent.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SignOutUnsentCompositionTests {
    /// The path every text send into the room starts with.
    static let sendPrefix = SendQueueCompositionTests.sendPrefix

    /// A refused message and one queued behind it in the room's lane: the question says "2 messages haven't been sent
    /// yet. Signing out discards them." before what it says about keys. Both are sent while the question is open (Try
    /// Again on the refused one, which the server now takes); at the press the sign-out goes ahead without asking
    /// again, and it discards nothing, as the queue counts at the press.
    @Test func theQuestionCountsUnsentMessagesAndASendThatCompletesMeanwhileIsNotDiscarded() async throws {
        // Arrange
        let open = try await SendQueueCompositionTests.launch()
        let transport = open.scene.transport
        transport.answer(.put, pathPrefix: Self.sendPrefix, status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"Not now"}"#)
        let first = SendQueueCompositionTests.message("first")
        let second = SendQueueCompositionTests.message("second")
        _ = try await open.session.surface.sends.submit(first, origin: .ui)
        _ = await SendQueueCompositionTests.item(first.transaction, in: open) { if case .failed = $0.phase { true } else { false } }
        _ = try await open.session.surface.sends.submit(second, origin: .ui)
        _ = await SendQueueCompositionTests.storedItem(second.transaction, in: open)
        let prompts = open.scene.prompts
        prompts.holds = true
        open.window.askToLeave(open.account.key, guest: false)
        await open.commandsSettled()
        let asked = prompts.confirmations.map(\.detail)
        transport.answer(.put, pathPrefix: Self.sendPrefix, status: 200, body: #"{"event_id":"$delivered:fabric.test"}"#)
        try await open.session.actions.retryOutgoing(first.transaction, in: SendQueueCompositionTests.room)
        let firstSent = await SendQueueCompositionTests.settledItem(first.transaction, in: open) { if case .sent = $0.phase { true } else { false } }
        let secondSent = await SendQueueCompositionTests.settledItem(second.transaction, in: open) { if case .sent = $0.phase { true } else { false } }

        // Act
        prompts.held.last?.answer(.confirmed)
        await open.commandsSettled()
        let discarded = open.window.statistics.signOutDiscards
        let questions = prompts.confirmations.count
        await open.close()

        // Assert
        #expect(asked.count == 1)
        #expect(asked.first?.hasPrefix("2 messages haven't been sent yet. Signing out discards them. This Mac's conversations") == true)
        #expect(firstSent != nil && secondSent != nil)
        #expect(questions == 1)
        #expect(discarded == [.counted(0)])
    }

    /// One refused message: the question says "1 message hasn't been sent yet. Signing out discards it." Another is
    /// written while the question is open and waits behind it; the press does not sign out but asks again with "2 messages", and Cancel
    /// there signs nothing out.
    @Test func aSendAddedWhileTheQuestionIsOpenHasItAskedAgain() async throws {
        // Arrange
        let open = try await SendQueueCompositionTests.launch()
        let transport = open.scene.transport
        transport.answer(.put, pathPrefix: Self.sendPrefix, status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"Not now"}"#)
        let first = SendQueueCompositionTests.message("first")
        _ = try await open.session.surface.sends.submit(first, origin: .ui)
        _ = await SendQueueCompositionTests.item(first.transaction, in: open) { if case .failed = $0.phase { true } else { false } }
        let prompts = open.scene.prompts
        prompts.holds = true
        open.window.askToLeave(open.account.key, guest: false)
        await open.commandsSettled()
        let later = SendQueueCompositionTests.message("later")
        _ = try await open.session.surface.sends.submit(later, origin: .ui)
        _ = await SendQueueCompositionTests.storedItem(later.transaction, in: open)

        // Act
        prompts.held.last?.answer(.confirmed)
        await open.commandsSettled()
        let details = prompts.confirmations.map(\.detail)
        prompts.held.last?.answer(.cancelled)
        await open.commandsSettled()
        let discarded = open.window.statistics.signOutDiscards
        let confirmed = open.window.statistics.departuresConfirmed
        await open.close()

        // Assert
        #expect(details.count == 2)
        #expect(details.first?.hasPrefix("1 message hasn't been sent yet. Signing out discards it. ") == true)
        #expect(details.last?.hasPrefix("2 messages haven't been sent yet. Signing out discards them. ") == true)
        #expect(discarded == [])
        #expect(confirmed == 0)
    }

    /// With nothing waiting the question reads as before: no sentence about unsent messages.
    @Test func withNothingWaitingTheQuestionReadsAsBefore() async throws {
        // Arrange
        let open = try await SendQueueCompositionTests.launch()
        let prompts = open.scene.prompts
        prompts.confirmation = .cancelled

        // Act
        open.window.askToLeave(open.account.key, guest: false)
        await open.commandsSettled()
        let details = prompts.confirmations.map(\.detail)
        await open.close()

        // Assert
        #expect(details.count == 1)
        #expect(details.first?.hasPrefix("This Mac's conversations and keys for this account are removed. ") == true)
    }
}
