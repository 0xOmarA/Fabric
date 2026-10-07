import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// BB-A26's system variant (backbone 4.4 lanes, EI 1.7 identity gate; R1-IC-02): a parked account-security command at
/// the head of its lane never blocks the outbound crypto an owner needs, across a quit and a simulated reboot.
@Suite(.serialized, .scratchDirectory)
struct ParkedSecurityHeadSystemTests {
    /// BB-A26: the app submits `account.deleteDevices` for the user's other device, which parks on interactive
    /// authentication; the app quits and bob claims the device's one-time keys; the agent acquires after a reboot
    /// (another boot session): the identity gate confirms, an encrypted reply the agent sends reaches nio decrypted, and
    /// a one-time-key upload completes, while the deletion stays parked. (The registration check of a `.mayPark` kind on an automatic lane, L13, is a lint and
    /// unit check of W0.4; a system test cannot register kinds.)
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)))
    func parkedAccountSecurityHeadNeverBlocksOutboundCrypto() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let app = try await scenario.launch(.app)
            let account = try await scenario.signedIn("parked", through: app)
            let other = try await SecondSession.login(account.user, in: scenario)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .encrypted)
            _ = try await bob.peer.send("start_sync", ["timeout_ms": 1_000])
            try await app.command(
                "submit",
                [
                    "account": .string(account.key.rawValue),
                    "raw": ["kind": "edge.deviceManagement", "payloadVersion": 1, "payload": ["action": "delete", "operation": ["devices": [.string(other.account.deviceID.rawValue)]]]],
                ])
            try await eventually("the deletion parks", timeout: .seconds(60), interval: .milliseconds(200)) {
                try await app.probe("intents", account: account.key).member("intents").elements().contains { (try? $0.decode(String.self, at: "kind")) == "account.deleteDevices" }
            }
            try await app.quit()
            try await scenario.claimOneTimeKeys(of: account, as: bob.account, count: 60)
            let mark = try await scenario.logMark()

            // Act
            let agent = try await scenario.launch(.agent, arguments: ["--boot-session", "0123456789abcdef0123456789abcdef"])
            try await agent.waitForOwning(account.key)
            try await agent.submitText("reply-bba26", to: room, account: account.key)
            let reply = try await bob.waitForMessage(body: "reply-bba26", timeout: .seconds(90))
            let uploads = try await scenario.proxy.finishedLog(since: mark, timeout: .seconds(60)) { $0.path == "/_matrix/client/v3/keys/upload" }
            let intents = try await agent.probe("intents", account: account.key).member("intents").elements()

            // Assert
            #expect(try reply.data.decode(Bool.self, at: "decrypted"))
            #expect(uploads.contains { $0.status == 200 })
            #expect(intents.contains { (try? $0.decode(String.self, at: "kind")) == "account.deleteDevices" })
            #expect(try await scenario.deviceExists(other.account))
        }
    }
}

extension SystemScenario {
    /// Claims `count` one-time keys of `account`'s device as `claimer`, emptying the server's supply so the owner must
    /// upload more.
    func claimOneTimeKeys(of account: SystemAccount, as claimer: TestAccount, count: Int) async throws {
        let request: JSONValue = ["one_time_keys": [JSONKey(account.user.userID.rawValue): [JSONKey(account.user.deviceID.rawValue): "signed_curve25519"]]]
        for _ in 0..<count {
            _ = try await instance.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/keys/claim", body: request), as: claimer)
                .requiring(status: 200..<300, path: "keys/claim")
        }
    }

    /// Whether the server still lists `device`'s device for its user.
    func deviceExists(_ device: TestAccount) async throws -> Bool {
        let response = try await instance.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/devices"), as: device)
            .requiring(status: 200..<300, path: "devices")
        return try response.document().root.member("devices").elements().contains { (try? $0.decode(String.self, at: "device_id")) == device.deviceID.rawValue }
    }
}
