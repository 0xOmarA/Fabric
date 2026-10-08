import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Verification with another user through the account runtime's own composition (EI 1.18, 1.24; DC 9.5, 12;
/// CR-W7-9): the system variant of W7.3's in-room tests, judged by a nio peer (vodozemac decrypts the request). The
/// incoming direction through the same composition is PN-S49's `inRoom` case (`AlertSystemTests`).
@Suite(.serialized, .scratchDirectory)
struct InRoomVerificationSystemTests {
    /// An app host's `e2ee.verification` start for bob, who shares no direct chat with the user: the owner's
    /// composition hands the request to DC's send pipeline, which creates the chat and sends bob an encrypted
    /// `m.key.verification.request` addressed to him from the user's device, offering SAS. bob joins and reads it
    /// from the chat's history.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)))
    func startingVerificationWithAUserSendsTheRequestIntoTheirNewChat() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let app = try await scenario.launch(.app)
            let account = try await scenario.signedIn("irv", through: app)
            let bob = try await scenario.peer("bob")
            try await bob.syncOnce()
            let start: JSONValue = ["start": ["target": "user", "user": .string(bob.account.userID.rawValue)]]

            // Act
            try await app.command(
                "submit", ["account": .string(account.key.rawValue), "raw": ["kind": "e2ee.verification", "payloadVersion": 1, "payload": start]])
            let invited = try await eventuallyFinds("bob is invited to a new chat", timeout: .seconds(90), interval: .milliseconds(200)) {
                try await bob.syncOnce().invited.first
            }
            let room = try RoomId(invited)
            try await bob.join(room)
            let request = try await eventuallyFinds("bob reads the request in the chat's history", timeout: .seconds(90), interval: .milliseconds(200)) {
                () async throws -> JSONView? in
                try await bob.syncOnce()
                let page = try await bob.peer.send("room_messages", ["room": .string(room.rawValue), "dir": "b", "limit": 50])
                return try page.member("events").elements().first { event in
                    (try? event["source"]?["content"]?.decode(String.self, at: "msgtype")) == "m.key.verification.request"
                }
            }
            let content = request["source"]?["content"]

            // Assert
            #expect(try request.decode(Bool.self, at: "decrypted"))
            #expect(try request.decode(String.self, at: "sender") == account.user.userID.rawValue)
            #expect(try content?.decode(String.self, at: "to") == bob.account.userID.rawValue)
            #expect(try content?.decode(String.self, at: "from_device") == account.user.deviceID.rawValue)
            #expect(try content?.decode([String].self, at: "methods").contains("m.sas.v1") == true)
        }
    }
}
