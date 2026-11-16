import FabricAppRole
import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// A report against tuwunel through the app's production composition (the lead's decision on the third audit's RP1):
/// one report goes to the server's administrators per press, and once its request has left this Mac it cannot be taken
/// back, which Don't Send then says. Bob reports his room with the backend `AccountSurface.admin.reporter` hands the
/// report form; the server's operator, the second person, reads the administrators' room, where tuwunel posts each
/// report it takes.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ReportWithdrawalIntegrationTests {
    @Test func aReportTheServerTookCannotBeTakenBackAndReachesTheAdministratorsOnce() async throws {
        try await AppSurfaceScenario.with(user: "bob") { scenario in
            // Arrange
            let room = try await RoomAdminSteps.roomHeld(["preset": "private_chat", "name": "Reported"], in: scenario)
            let reason = "report-\(UUID().uuidString)"
            let reporter = scenario.surface.admin.reporter

            // Act
            let submission = await reporter.submit(.room(room), reason: reason)
            guard case .recorded(let ticket) = submission else {
                Issue.record("the report was not recorded: \(submission)")
                return
            }
            let end = await reporter.end(of: ticket)
            let withdrawal = await reporter.withdraw(ticket)
            let operatorAccount = try await scenario.server.operatorAccount()
            let adminRoom = try await scenario.server.adminRoomID()
            let posts = try await Self.bodies(of: adminRoom, readBy: operatorAccount, in: scenario).filter { $0.contains(reason) }

            // Assert
            #expect(end == .sent)
            #expect(withdrawal == .alreadyLeft)
            #expect(posts.count == 1, "\(posts)")
            #expect(posts.first?.contains(room.rawValue) == true)
        }
    }

    /// The bodies of every message in `room`, read from the server by `reader`, paged to the start.
    static func bodies(of room: String, readBy reader: TestAccount, in scenario: AppSurfaceScenario) async throws -> [String] {
        var bodies: [String] = []
        var from: String?
        repeat {
            var query = ["dir": "b", "limit": "100"]
            if let from {
                query["from"] = from
            }
            let path = "/_matrix/client/v3/rooms/\(PublishedRooms.encoded(room))/messages"
            let root = try await scenario.server.request(RawAdminRequest(method: .get, path: path, query: query), as: reader)
                .requiring(status: 200..<300, path: "messages").document().root
            for event in try root.member("chunk").elements() {
                if case .object(let content)? = try? event.member("content").value() as JSONValue, case .string(let body)? = content["body"] {
                    bodies.append(body)
                }
            }
            from = try root.decodeIfPresent(String.self, at: "end")
        } while from != nil
        return bodies
    }
}
