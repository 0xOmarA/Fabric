import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Testing

/// Taking a report back through the app's own composition (the lead's decision on the third audit's RP1): a report
/// none of whose request has left this Mac is removed by Don't Send and never sent; a report the server already took
/// cannot be taken back, and the server got it once. The wire is the scene's scripted transport, whose log is what the
/// server was sent.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ReportWithdrawalCompositionTests {
    /// The report path of the scene's first room.
    static let path = "/_matrix/client/v3/rooms/!room0:fabric.test/report"

    /// A report whose one attempt failed before a byte of it was written (no connection) has sent nothing: Don't Send
    /// removes it, the form's follow ends withdrawn, and no later attempt is made.
    @Test func aReportWhoseRequestNeverLeftIsTakenBackAndNotSentAgain() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let transport = open.scene.transport
        transport.hold(.post, Self.path)
        let reporter = open.session.surface.admin.reporter

        // Act
        let submission = await reporter.submit(.room(open.rooms[0]), reason: "Spam")
        guard case .recorded(let ticket) = submission else {
            Issue.record("the report was not recorded: \(submission)")
            await open.close()
            return
        }
        let following = open.scene.begin("test.followReport") { await reporter.end(of: ticket) }
        await open.scene.settle { transport.count(.post, Self.path) == 1 }
        let failed = transport.failHeld()
        _ = await open.scene.rest()
        let withdrawal = await reporter.withdraw(ticket)
        let end = await open.scene.result(of: following)
        _ = await open.scene.rest()
        let started = transport.count(.post, Self.path)
        await open.close()

        // Assert
        #expect(failed >= 1, "the held report request was failed before a byte of it left")
        #expect(withdrawal == .withdrawn)
        #expect(end == .withdrawn)
        #expect(started == 1)
    }

    @Test func aReportTheServerTookCannotBeTakenBack() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let transport = open.scene.transport
        transport.answer(.post, Self.path, status: 200, body: "{}")
        let reporter = open.session.surface.admin.reporter

        // Act
        let submission = await reporter.submit(.room(open.rooms[0]), reason: "Spam")
        guard case .recorded(let ticket) = submission else {
            Issue.record("the report was not recorded: \(submission)")
            await open.close()
            return
        }
        let end = await reporter.end(of: ticket)
        let withdrawal = await reporter.withdraw(ticket)
        _ = await open.scene.rest()
        let sent = transport.count(.post, Self.path)
        await open.close()

        // Assert
        #expect(end == .sent)
        #expect(withdrawal == .alreadyLeft)
        #expect(sent == 1)
    }
}
