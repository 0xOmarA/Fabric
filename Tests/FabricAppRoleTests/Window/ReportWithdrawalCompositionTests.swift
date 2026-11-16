import FabricAppRole
import FabricCore
import FabricUI
import FabricWork
import Foundation
import Testing

/// Taking a report back through the app's own composition (the lead's decision on the third audit's RP1): a report
/// recorded while the Mac has no network path has sent nothing, so Don't Send removes it and the server never gets it,
/// even once the path returns; a report the server already took cannot be taken back, and the server got it once. The
/// wire is the scene's scripted transport, whose log is what the server was sent.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ReportWithdrawalCompositionTests {
    /// The report path of the scene's first room.
    static let path = "/_matrix/client/v3/rooms/!room0:fabric.test/report"

    @Test func aReportRecordedOfflineIsTakenBackAndNeverReachesTheServer() async throws {
        // Arrange
        let events = ScriptedSystemEvents()
        let open = try await OpenWindow.launch(rooms: 1, systemEvents: events)
        await open.waitUntilOwned()
        let transport = open.scene.transport
        transport.answer(.post, Self.path, status: 200, body: "{}")
        events.goOffline()
        await open.scene.settle { open.session.health.isOffline }
        let reporter = open.session.surface.admin.reporter
        let feed = open.session.surface.feed

        // Act
        let submission = await reporter.submit(.room(open.rooms[0]), reason: "Spam")
        guard case .recorded(let ticket) = submission else {
            Issue.record("the report was not recorded: \(submission)")
            await open.close()
            return
        }
        _ = try await open.scene.waitForIntentStates("sync.roomAdmin", of: open.account.key, feed: feed) { !$0.isEmpty }
        let withdrawal = await reporter.withdraw(ticket)
        let end = await reporter.end(of: ticket)
        events.goOnline()
        await open.scene.settle { !open.session.health.isOffline }
        _ = await open.scene.rest()
        let sent = transport.count(.post, Self.path)
        await open.close()

        // Assert
        #expect(withdrawal == .withdrawn)
        #expect(end == .withdrawn)
        #expect(sent == 0)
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
