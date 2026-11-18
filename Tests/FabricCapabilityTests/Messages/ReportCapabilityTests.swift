import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Report Message… through the app as it ships (`client-server-api` reporting content, `POST /rooms/{roomId}/report/
/// {eventId}`): Alice takes Report Message… in the More menu of Bob's message, gives a reason and sends; tuwunel answers
/// the report request for that event (tuwunel keeps no report inbox a client can read, so its answer at the app's
/// listener is the server's side), and the form says the report was sent. Her own message's menu has no Report.
///
/// Breakage (recorded 2026-11-12): the message menu without Report, as it was before this test: the action is not offered.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ReportCapabilityTests {
    /// Alice reports Bob's message with a reason: tuwunel answers `POST .../report/{event}` with success once, the form
    /// ends sent, and Alice's own message offers no Report.
    @Test func reportFromTheMessageMenuReachesTuwunel() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let message = try await bob.sendText("Buy cheap watches", to: room)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.settle("Bob's message in Alice's timeline") { (try? app.shownItem(message)) != nil }
            try await app.send("Hello")
            try await app.settle("Alice's message placed") { (try? app.shownMessages().contains { $0.sender == alice.userID }) == true }
            let own = try #require(try app.shownMessages().first { $0.sender == alice.userID }).event
            let window = try app.window
            let mark = try await app.listener.logMark()

            // Act
            let offeredOnOwn = app.offeredActions(on: own)
            try await app.perform(.report, on: message)
            try await app.settle("the report form") { window.form.map { if case .report = $0.kind { true } else { false } } == true }
            guard let form = window.form, case .report(let model) = form.kind else {
                Issue.record("no report form")
                return
            }
            await app.act { model.send(reason: "Spam") }
            try await app.settle("the report sent") { model.state == .sent }

            // Assert
            let reports = try await app.listener.log(since: mark).filter { $0.method == "POST" && $0.path.contains("/report/") }
            #expect(reports.map { $0.path.removingPercentEncoding } == ["/_matrix/client/v3/rooms/\(room.rawValue)/report/\(message.rawValue)"])
            #expect(reports.map(\.status) == [200])
            #expect(model.target == .event(room, message))
            #expect(!offeredOnOwn.contains(TimelineRowAction.report.title))
        }
    }
}
