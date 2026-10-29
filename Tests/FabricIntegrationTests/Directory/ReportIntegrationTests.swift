import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// Reports against tuwunel (`report_content.yaml`): an event, a room and a user are reported as intents, tuwunel
/// forwards each to its administrators' room, and a report of an event the server does not know is refused with the
/// server's code instead of being dropped.
@Suite(.scratchDirectory)
struct ReportIntegrationTests {
    /// The three reports reach the server's administrators with their reasons and the reported event, read from the
    /// admin room as the server's operator (Alice is no administrator); an event the server has never seen is refused
    /// as unknown and the intent fails with that code.
    @Test(.engineGate(.shared), .reservedServerSlots(1))
    func reportContentBehavesAgainstTuwunel() async throws {
        try await EngineFixture.with(suite: "w122-report") { fixture in
            // Arrange
            let owner = try await AdminOwner.acquire(fixture, setup: SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain")))
            let bob = try await fixture.net.instance.registerUser(prefix: "bob")
            let executor = try EndpointExecutor(instance: fixture.net.instance)
            let room = try await fixture.createRoom(name: "Moderated", invite: [bob.userID])
            _ = try await executor.expect(JoinRoom(roomIdOrAlias: .room(room)), as: bob)
            let content = JSONObject(members: [JSONObject.Member(key: "msgtype", value: "m.text"), JSONObject.Member(key: "body", value: "buy my coins")])
            let offending = try await executor.expect(
                SendMessage(roomId: room, eventType: try EventType("m.room.message"), txnId: .generate(), content: content), as: bob
            ).eventId
            let unknown = try EventId("$neverseen:\(fixture.net.instance.serverName)")

            // Act
            let outcome = try await owner.running(sync: .off) { _ in
                let event = try await owner.settled(
                    try await owner.submit(RoomAdminCommand(.reportEvent(room, offending, reason: .stated("spam"))), lane: .independent), "report the event")
                let wholeRoom = try await owner.settled(
                    try await owner.submit(RoomAdminCommand(.reportRoom(room, reason: "off-topic")), lane: .independent), "report the room")
                let person = try await owner.settled(
                    try await owner.submit(RoomAdminCommand(.reportUser(bob.userID, reason: "harassment")), lane: .independent), "report the user")
                let missingIntent = try await owner.submit(RoomAdminCommand(.reportEvent(room, unknown, reason: .none)), lane: .independent)
                let missing = try await owner.settled(missingIntent, "report the unknown event")
                return ReportOutcome(event: event, room: wholeRoom, user: person, missing: missing, missingReason: try await owner.terminalReason(of: missingIntent))
            }
            await owner.release()
            let adminRoom = try RoomId(try await fixture.net.instance.adminRoomID())
            let adminMessages = try await fixture.history(of: adminRoom, as: try await fixture.net.instance.admin()).compactMap(\.body)
            let notFound = try ErrorCode("M_NOT_FOUND")

            // Assert
            #expect(outcome.event == .succeeded)
            #expect(outcome.room == .succeeded)
            #expect(outcome.user == .succeeded)
            #expect(outcome.missing == .failed)
            #expect(outcome.missingReason == .some(.known(.rejected(notFound))))
            #expect(adminMessages.contains { $0.contains("Report Reason: spam") && $0.contains(offending.rawValue) })
            #expect(adminMessages.contains { $0.contains("off-topic") && $0.contains(room.rawValue) })
            #expect(adminMessages.contains { $0.contains("harassment") && $0.contains(bob.userID.rawValue) })
        }
    }
}

/// What the report test saw.
private struct ReportOutcome: Sendable {
    /// How the event report ended.
    let event: IntentSettlement
    /// How the room report ended.
    let room: IntentSettlement
    /// How the user report ended.
    let user: IntentSettlement
    /// How the report of an unknown event ended.
    let missing: IntentSettlement
    /// Why it failed.
    let missingReason: ReasonColumn<TerminalReason>?
}
