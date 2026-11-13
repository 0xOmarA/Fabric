import FabricAPI
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import FabricWork
import Testing

/// The waits of an encrypted send that nothing can go around, in the production app (EI 1.17; DC 12.3): while one
/// lasts, the row says what it waits for; after its bound (`ShareBounds.answerBound`, three minutes) the message is "Not
/// sent" with its reason and Try Again, nothing of it left the Mac, a late answer does not send it by itself, and Try
/// Again sends it once. The window's account surface submits and retries as the composer and the fix menu do; the
/// in-process homeserver of `ServerTimeSendCompositionTests` answers, holds, or releases the requests, and its record of
/// them is what is checked.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SendWaitsCompositionTests {
    /// The room.
    nonisolated static let room = ServerTimeSendCompositionTests.room

    /// A relaunch while the server gives no answer at all: the identity gate stays confirmed from the earlier run (the
    /// same boot session), so the message waits only for the server, "Waiting for the server"; after three minutes it is
    /// not sent because the server is not answering; when the server answers again nothing is sent, and Try Again sends
    /// it once.
    @Test func sendWithNoAnswerFromTheServerIsNotSentAfterTheBoundAndTryAgainSendsItOnce() async throws {
        // Arrange
        let first = try await ServerTimeSendCompositionTests.launch(.dayBehind)
        _ = try await ServerTimeSendCompositionTests.send("before", in: first, expecting: 1)
        await first.close()
        let server = first.scene.server
        let silent = ServerTimeSendCompositionTests.patterns
        silent.forEach { server.hold($0) }
        let open = await ServerTimeSendCompositionTests.relaunch(first)
        let transaction = try await ServerTimeSendCompositionTests.submit("while silent", in: open)
        let waiting = await Self.phase(transaction, in: open)

        // Act
        await open.scene.time.advance(by: ShareBounds.answerBound + .seconds(1))
        let failed = await Self.phase(transaction, in: open)
        let putsAtFailure = ServerTimeSendCompositionTests.puts(of: transaction, in: open)
        silent.forEach { _ = server.release($0) }
        await open.scene.time.advance(by: .seconds(120))
        let putsAfterLateAnswers = ServerTimeSendCompositionTests.puts(of: transaction, in: open)
        try await open.session.actions.retryOutgoing(transaction, in: Self.room)
        let resent = await ServerTimeSendCompositionTests.advanceUntil(open) { ServerTimeSendCompositionTests.puts(of: transaction, in: open) >= 1 }
        await open.scene.time.advance(by: .seconds(60))
        let putsAfterTryAgain = ServerTimeSendCompositionTests.puts(of: transaction, in: open)
        let sent = await Self.phase(transaction, in: open)
        await open.close()

        // Assert
        #expect(waiting == .waiting(.serverAnswer))
        #expect(failed == .failed(.serverNotAnswering))
        #expect(putsAtFailure == 0)
        #expect(putsAfterLateAnswers == 0)
        #expect(resent)
        #expect(putsAfterTryAgain == 1)
        #expect(sent == .sent(try EventId(ServerTimeSendCompositionTests.eventId(of: ServerTimeSendCompositionTests.encryptedSend + transaction.rawValue))))
    }

    /// The identity gate's marker read gets no answer: the message waits "Checking this Mac's identity"; after three
    /// minutes it is not sent because Fabric could not confirm this Mac's identity; when the marker is answered and the
    /// gate confirms, nothing is sent, and Try Again sends it once.
    @Test func sendWhoseIdentityCheckGetsNoAnswerIsNotSentAfterTheBoundAndTryAgainSendsItOnce() async throws {
        // Arrange
        let open = try await ServerTimeSendCompositionTests.launch(.dayBehind, markers: false)
        let transaction = try await ServerTimeSendCompositionTests.submit("unconfirmed", in: open)
        let waiting = await Self.phase(transaction, in: open)

        // Act
        await open.scene.time.advance(by: ShareBounds.answerBound + .seconds(1))
        let failed = await Self.phase(transaction, in: open)
        let putsAtFailure = ServerTimeSendCompositionTests.puts(of: transaction, in: open)
        ServerTimeSendCompositionTests.answerMarkers(on: open.scene.server)
        await open.scene.time.advance(by: .seconds(600))
        let putsAfterLateAnswers = ServerTimeSendCompositionTests.puts(of: transaction, in: open)
        try await open.session.actions.retryOutgoing(transaction, in: Self.room)
        let resent = await ServerTimeSendCompositionTests.advanceUntil(open) { ServerTimeSendCompositionTests.puts(of: transaction, in: open) >= 1 }
        await open.scene.time.advance(by: .seconds(60))
        let putsAfterTryAgain = ServerTimeSendCompositionTests.puts(of: transaction, in: open)
        await open.close()

        // Assert
        #expect(waiting == .waiting(.identityCheck))
        #expect(failed == .failed(.identityUnconfirmed))
        #expect(putsAtFailure == 0)
        #expect(putsAfterLateAnswers == 0)
        #expect(resent)
        #expect(putsAfterTryAgain == 1)
    }

    /// The identity gate's marker edit reads the account's devices (`GET /devices`); a server that never answers that
    /// read holds the gate only until the request's deadline, after which the edit goes on without the list (dropping no
    /// device's marker), the gate confirms, and the message goes out once.
    @Test func identityCheckWhoseDevicesReadGetsNoAnswerStillConfirmsAndTheMessageGoes() async throws {
        // Arrange
        let devices = RequestPattern(.get, ServerTimeSendCompositionTests.devicesPath)
        let open = try await ServerTimeSendCompositionTests.launch(.dayBehind, held: [devices])
        let transaction = try await ServerTimeSendCompositionTests.submit("devices unread", in: open)

        // Act
        let went = await ServerTimeSendCompositionTests.advanceUntil(open) { ServerTimeSendCompositionTests.puts(of: transaction, in: open) >= 1 }
        let phase = await Self.phase(transaction, in: open)
        let asked = open.scene.server.exchanges(matching: devices).count
        let answered = open.scene.server.exchanges(matching: devices).filter { $0.disposition != .parked && $0.disposition != .withdrawn }.count
        await open.close()

        // Assert
        #expect(went, "the message is \(String(describing: phase))")
        #expect(ServerTimeSendCompositionTests.puts(of: transaction, in: open) == 1)
        #expect(asked >= 1)
        #expect(answered == 0)
    }

    /// The phase of the outgoing item `transaction` once the window is at rest.
    static func phase(_ transaction: TransactionId, in open: OpenWindow) async -> OutgoingPhase? {
        await ServerTimeSendCompositionTests.phase(of: transaction, in: open)
    }
}
