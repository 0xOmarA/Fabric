import AppKit
import FabricAppRole
import FabricCore
import FabricStore
import FabricStrings
import FabricSync
import FabricUI
import FabricTestScratchTesting
import FabricWork
import Testing

@testable import FabricPresentation

/// What the window does when turning encryption on failed at the server (DC 9.4): the bar in the composer's place says so
/// with Keep Unencrypted and Try Again, each reaching its own action; and a message held meanwhile and kept unencrypted
/// goes only through its Send…, which asks first whether to send it unencrypted.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct EncryptionChangeFailedCompositionTests {
    /// The failed change's bar: its line, Keep Unencrypted then the forward Try Again, each calling only its action.
    @Test func theBarSaysSoAndEachChoiceCallsItsAction() {
        // Arrange
        var called: [String] = []
        let bar = RoomStandingBar(
            actions: RoomStandingActions(
                accept: { _ in called.append("accept") }, decline: { called.append("decline") }, retryEncryption: { called.append("retry") },
                keepUnencrypted: { called.append("keep") }))
        let content = RoomStandingBar.content(of: .encryptionChangeFailed)
        guard case .bar(let shown) = content else {
            Issue.record("a failed change keeps the composer: \(content)")
            return
        }
        bar.show(shown)

        // Act
        bar.keepUnencryptedButton.performClick(nil)
        bar.retryEncryptionButton.performClick(nil)

        // Assert
        #expect(shown == StandingBarContent(line: L10n.encryptionChangeFailed(), buttons: [.keepUnencrypted, .retryEncryption]))
        #expect(!bar.keepUnencryptedButton.isHidden && !bar.retryEncryptionButton.isHidden)
        #expect(bar.acceptButton.isHidden && bar.declineButton.isHidden)
        #expect(called == ["keep", "retry"])
    }

    /// Send… on a message kept unencrypted asks "Send without encryption?" first; confirmed, it queues one retry of the
    /// row's transaction.
    @Test func sendUnencryptedAsksFirstThenSends() async throws {
        // Arrange
        let bench = try await WindowBench.launch(rooms: 1, messages: 1)
        try await bench.open.showRoomWithRows(bench.open.rooms[0])
        let (transaction, row) = try Self.keptUnencrypted()
        let before = try await bench.commandKinds()

        // Act
        bench.window.pane.perform(.sendUnencrypted, on: row, in: bench.open.timelineKey)
        _ = await bench.scene.rest()
        let after = try await bench.commandKinds()
        let retries = try await bench.commands(of: RetryOutgoingCommand.self)
        let asked = bench.scene.prompts.confirmations.map(\.message)
        await bench.close()

        // Assert
        #expect(asked == [L10n.sendUnencryptedQuestion()])
        #expect(after == before + [RetryOutgoingCommand.kind.rawValue])
        #expect(retries.map(\.item) == [transaction])
        #expect(retries.map(\.unencrypted) == [true], "Send… carries the person's yes to sending unencrypted")
    }

    /// Cancelling the question sends nothing.
    @Test func cancellingTheQuestionSendsNothing() async throws {
        // Arrange
        let bench = try await WindowBench.launch(rooms: 1, messages: 1)
        try await bench.open.showRoomWithRows(bench.open.rooms[0])
        bench.scene.prompts.confirmation = .cancelled
        let (_, row) = try Self.keptUnencrypted()
        let before = try await bench.commandKinds()

        // Act
        bench.window.pane.perform(.sendUnencrypted, on: row, in: bench.open.timelineKey)
        _ = await bench.scene.rest()
        let after = try await bench.commandKinds()
        let asked = bench.scene.prompts.confirmations.count
        await bench.close()

        // Assert
        #expect(asked == 1)
        #expect(after == before)
    }

    /// The row of a message held while the change failed and kept unencrypted: its line and its fixes.
    @Test func aKeptUnencryptedMessageOffersSendAndDelete() throws {
        // Arrange
        let (_, row) = try Self.keptUnencrypted()
        guard case .outgoing(let echo) = row.content else {
            Issue.record("not an outgoing row")
            return
        }

        // Act
        let state = SendingState(echo)
        let fixes = SendingFixes(echo, server: "example.org")

        // Assert
        #expect(state == .failure(L10n.timelineNotSentKeptUnencrypted()))
        #expect(fixes?.inline == .sendUnencrypted)
        #expect(fixes?.actions.prefix(2) == [.sendUnencrypted, .deleteUnsent])
    }

    /// A message waiting behind one that was not sent says why it waits and where the way out is, never "Sending…".
    @Test func aMessageBehindANotSentOneSaysWhyItWaits() throws {
        // Arrange
        let transaction = try TransactionId("behind-1")
        let echo = OutgoingEchoItem(transaction: transaction, kind: .message, body: UserText("later"), phase: .queued, queue: .behindNotSent)

        // Act
        let state = SendingState(echo)

        // Assert
        #expect(state == .status(L10n.timelineWaitingBehindNotSent()))
        #expect(state != .status(L10n.timelineSending()))
    }

    /// A row held while the change failed, then kept unencrypted.
    static func keptUnencrypted() throws -> (TransactionId, TimelineItem) {
        let transaction = try TransactionId("kept-1")
        let echo = OutgoingEchoItem(
            transaction: transaction, kind: .message, body: UserText("held"), phase: .failed(.keptUnencrypted), queue: .failed(.preconditionFailed))
        return (transaction, TimelineItem(id: .item(.outgoing(transaction)), content: .outgoing(echo)))
    }
}
