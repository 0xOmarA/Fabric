import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// A device told "the key follows" whose key claim found no key is claimed again at a growing pace (the audit's B-3),
/// against tuwunel and nio: carol joins, and the proxy takes her one-time keys out of the claim's answer, as a server
/// answers for a device that used them all up. Before, she was claimed again only by a send an hour later, and nothing
/// alice sent reached her meanwhile. Time moves in steps under a request's 30 s deadline, so every claim reaches the
/// server.
@Suite(.scratchDirectory)
struct OwedKeyClaimIntegrationTests {
    /// Three claims find no key for carol: the send goes at once without waiting for them, and the claim asks again 2 s,
    /// 4 s and 8 s after each answer; the fourth claim gets her key, her device receives the message's key with no send
    /// after, her nio decrypts it, and no claim follows in the next half hour.
    @Test
    func aDeviceWithNoKeyLeftIsClaimedAgainAtAGrowingPaceUntilItGetsTheKey() async throws {
        try await EncryptionScenario.with { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let carol = try await scenario.register("carol")
            let nio = try await scenario.nio(bob)
            let carolsNio = try await scenario.nio(carol)
            let room = try await scenario.encryptedRoom(createdBy: nio)
            let device = scenario.device
            let run = try await device.withEngine { engine in
                let driver = SendDriver(device: device, engine: engine)
                _ = try await driver.send(try .text("before carol"), to: room).sent()
                try await Self.join(carol, carolsNio, to: room, invitedBy: nio, in: scenario)
                _ = try await scenario.proxy.addRule(
                    ProxyMatch(method: .post, path: "^/_matrix/client/v3/keys/claim$"),
                    .rewrite([.delete(path: "one_time_keys/\(carol.userID.rawValue)")]), times: 3)
                let eventsBefore = try await scenario.puts(containing: "/send/m.room.encrypted/").count

                // Act
                let sending = driver.start(try .text("owed to carol"), to: room)
                try await scenario.settle()
                let eventsAtOnce = try await scenario.puts(containing: "/send/m.room.encrypted/").count - eventsBefore
                if eventsAtOnce == 0 {
                    try await scenario.advance(by: .seconds(10), inStepsOf: .seconds(1))
                }
                let sent = try await sending.value.sent()
                var claimedAt = [0]
                var claims = try await Self.claims(in: scenario)
                for second in 1...20 {
                    try await scenario.advance(by: .seconds(1))
                    let now = try await Self.claims(in: scenario)
                    if now > claims {
                        claimedAt.append(second)
                    }
                    claims = now
                }
                try await scenario.advance(by: .seconds(1_800))
                let claimsAfter = try await Self.claims(in: scenario)
                let liveClaims = try await Self.liveClaims(in: device.store)
                let eventsAfter = try await scenario.puts(containing: "/send/m.room.encrypted/").count - eventsBefore
                try await carolsNio.syncOnce()
                let decrypted = try await Self.decrypted(sent, by: carolsNio, in: room)
                return (sent: sent, eventsAtOnce: eventsAtOnce, claimedAt: claimedAt, claims: claims, claimsAfter: claimsAfter,
                        liveClaims: liveClaims, eventsAfter: eventsAfter, decrypted: decrypted)
            }

            // Assert
            await nio.stop()
            await carolsNio.stop()
            #expect(run.sent.outcome == .withheldFrom([WithheldDevice(user: carol.userID, target: .device(carol.deviceID), code: .noOlm)]))
            #expect(run.eventsAtOnce == 1)
            #expect(run.claimedAt == [0, 2, 6, 14])
            #expect(run.claimsAfter == run.claims)
            #expect(run.liveClaims == 0)
            #expect(run.eventsAfter == 1)
            #expect(run.decrypted == true)
        }
    }

    /// Carol's claims keep finding no key; she signs her device out, alice's next sync reads her list without it, and
    /// the claim that comes due then is the last: a device that left its owner's list no longer qualifies.
    @Test
    func aDeviceThatLeavesItsOwnersListIsClaimedNoLonger() async throws {
        try await EncryptionScenario.with { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let carol = try await scenario.register("carol")
            let nio = try await scenario.nio(bob)
            let carolsNio = try await scenario.nio(carol)
            let room = try await scenario.encryptedRoom(createdBy: nio)
            let device = scenario.device
            let run = try await device.withEngine { engine in
                let driver = SendDriver(device: device, engine: engine)
                _ = try await driver.send(try .text("before carol"), to: room).sent()
                try await Self.join(carol, carolsNio, to: room, invitedBy: nio, in: scenario)
                _ = try await scenario.proxy.addRule(
                    ProxyMatch(method: .post, path: "^/_matrix/client/v3/keys/claim$"),
                    .rewrite([.delete(path: "one_time_keys/\(carol.userID.rawValue)")]))
                let claimsBefore = try await Self.claims(in: scenario)
                _ = try await driver.send(try .text("owed to carol"), to: room).sent()
                let claimsAtSend = try await Self.claims(in: scenario) - claimsBefore
                try await scenario.advance(by: .seconds(7), inStepsOf: .seconds(1))
                let claimsWhileListed = try await Self.claims(in: scenario) - claimsBefore
                await carolsNio.stop()

                // Act
                _ = try await scenario.server.request(
                    RawAdminRequest(method: .post, path: "/_matrix/client/v3/logout", body: .object(JSONObject())), as: carol)
                try await device.sync()
                try await scenario.settle()
                try await scenario.advance(by: .seconds(1_800))
                let claimsAfter = try await Self.claims(in: scenario) - claimsBefore
                let liveClaims = try await Self.liveClaims(in: device.store)
                return (claimsAtSend: claimsAtSend, claimsWhileListed: claimsWhileListed, claimsAfter: claimsAfter, liveClaims: liveClaims)
            }

            // Assert
            await nio.stop()
            #expect(run.claimsAtSend == 1)
            #expect(run.claimsWhileListed == 3)
            #expect(run.claimsAfter == run.claimsWhileListed + 1)
            #expect(run.liveClaims == 0)
        }
    }

    /// Carol joins `room` at `nio`'s invitation and alice's device reads her membership.
    static func join(_ carol: TestAccount, _ carolsNio: NioPeer, to room: RoomId, invitedBy nio: NioPeer, in scenario: EncryptionScenario)
        async throws
    {
        try await nio.invite(carol.userID, to: room)
        try await carolsNio.syncOnce()
        try await carolsNio.join(room)
        try await carolsNio.syncOnce()
        try await scenario.device.sync()
        try await scenario.settle()
    }

    /// The key claims the proxy has seen.
    static func claims(in scenario: EncryptionScenario) async throws -> Int {
        try await scenario.proxy.log().filter { $0.method == "POST" && $0.path.hasSuffix("/keys/claim") }.count
    }

    /// The key claims still live in `store`.
    static func liveClaims(in store: E2EEStore) async throws -> Int {
        try await store.read { txn throws(StoreFailure) in try txn.query(LiveIntentProbe.live, NoBindings()) }
            .filter { $0.kind == ClaimKeysKind.id.rawValue }.count
    }

    /// Whether carol's nio decrypted `sent`, read from her room's history.
    static func decrypted(_ sent: SentEvent, by carolsNio: NioPeer, in room: RoomId) async throws -> Bool? {
        let history = try await carolsNio.peer.send("room_messages", ["room": .string(room.rawValue), "limit": 20])
        return try history.member("events").elements().first { (try? $0.decode(String.self, at: "event_id")) == sent.event.rawValue }
            .map { try $0.decode(Bool.self, at: "decrypted") }
    }
}
