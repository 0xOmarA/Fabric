import FabricAPI
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestServer
import Foundation
import Testing

/// A slow but flowing response is never cut by Fabric (backbone 6.4, 3.3; PN 1.10.2; C2, C82; attacks R1-P1, R1-P2):
/// the agent role with its watchdog, ledger and poster waits for a skeleton whose first byte comes after 90 s and whose
/// body then flows at 4 KB per second, all on the in-process rig's server clock (`MemoryHomeserver.pace`), which moves
/// with the agent's clocks as one timeline, so the body's last byte comes at a known second and nothing races.
@Suite(.scratchDirectory)
struct FlowingResponseSystemTests {
    /// How much skeleton state the room holds: sixteen `m.space.child` events of about 64 KB, about 1 MB in all, so
    /// the body flows for over four minutes, longer than every silence the watchdog measures.
    static let stateEvents = 16
    /// The padding of each state event.
    static let padding = 64_000

    /// BB-A24: a new device of a user in a room with about 1 MB of skeleton state signs in through an agent member;
    /// the server answers the skeleton's head after 90 s and then its body at 4 KB per second. The rig then moves on
    /// past ten minutes. The agent asks for the skeleton once and receives all of it, the store reaches `initialized`,
    /// and health shows progress (catching up) and never a stall.
    @Test func flowingBodyOnTheServerClockIsNeverCut() async throws {
        try await HostRig.with(named: "flowing") { rig in
            // Arrange
            IdleServer.answer(rig.server)
            let user = try rig.model.registerUser("flowing")
            let creatorAccount = try rig.model.registerUser("creator")
            let creator = try InProcessPeer(connection: rig.server, account: creatorAccount)
            let firstDevice = try InProcessPeer(connection: rig.server, account: user)
            let room = try await creator.createRoom(inviting: [user.userId], encrypted: false)
            try await firstDevice.join(room)
            for index in 0..<Self.stateEvents {
                try await FlowingState.putChild(index, padding: Self.padding, in: room, as: creatorAccount, on: rig.server)
            }
            let pacing = try BodyPacing(firstByte: .seconds(90), bytesPerSecond: 4_096)
            rig.server.pace(FlowingState.initialSync, pacing)
            let agent = try await rig.launch(.agent)
            let device = try rig.model.addDevice(for: user)

            // Act
            let account = try await FlowingState.provision(device, through: agent)
            _ = try await agent.waitForOwning(account)
            try await rig.time.advance(by: .seconds(700))
            let bodies = rig.server.pacedBodies
            let initialSyncs = rig.server.exchanges(matching: .sync).filter { !$0.request.query.contains { $0.name == "since" } }
            let lifecycle = try await agent.probe("position", account: account).decode(String.self, at: "lifecycle")
            let health = agent.events(named: "health").compactMap { try? $0.data.decode(String.self, at: "health") }

            // Assert
            #expect(bodies.count == 1)
            #expect(bodies.first?.flow == .completed)
            #expect(bodies.first.map { $0.delivered == $0.size } == true)
            #expect((bodies.first?.size ?? 0) > Self.stateEvents * Self.padding)
            #expect(initialSyncs.count == 1)
            #expect(lifecycle == "initialized")
            #expect(health.contains { $0.hasPrefix("catchingUp") })
            #expect(!health.contains { $0.contains("syncStalled") })
        }
    }
}

/// The room state and sign-in of the flowing-response test.
enum FlowingState {
    /// `GET /sync` with no `since`, whatever its caller: the skeleton, the first request of a new device. The
    /// pattern names the path only; the test paces the first answer, the skeleton.
    static let initialSync = RequestPattern.sync

    /// Writes the `m.space.child` state event number `index`, its content padded to about `padding` bytes, as `account`.
    static func putChild(_ index: Int, padding: Int, in room: RoomId, as account: ModelAccount, on server: MemoryHomeserver) async throws {
        let content: JSONValue = ["via": ["fabric.test"], "pad": .string(String(repeating: "x", count: padding))]
        let request = ServerRequest(
            .put, "/_matrix/client/v3/rooms/\(RigPath.segment(room.rawValue))/state/m.space.child/\(RigPath.segment("!child\(index):fabric.test"))",
            body: .bytes(content.encoded()), caller: .bearer(account.accessToken))
        guard case .answered(let answer) = await server.exchange(request), answer.status == 200 else {
            throw RigCatchUpFailure.refused("state m.space.child \(index)")
        }
    }

    /// Signs `device`, a new device of an existing user, in through `host` (`provision`); returns the account key.
    static func provision(_ device: ModelAccount, through host: RigHost) async throws -> AccountKey {
        let result = try await host.command(
            "provision",
            [
                "user": .string(device.userId.rawValue), "device": .string(device.deviceId.rawValue),
                "accessToken": .string(device.accessToken.revealForAuthorizationHeader()), "homeserver": .string(HostRig.homeserver),
            ])
        return try result.decode(AccountKey.self, at: "account")
    }
}
