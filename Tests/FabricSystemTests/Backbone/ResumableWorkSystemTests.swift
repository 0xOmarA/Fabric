import FabricAPI
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricTestScratchTesting
import FabricTestServer
import Foundation
import Testing

/// Multi-step work that outlives an owner (backbone 2.1, 3.2 step 4; DC 6.5, 6.9; attacks R3-INTEGRITY-06,
/// R3-PERFORMANCE-03, R3-PERFORMANCE-07), on the in-process `HostRig`: acquisition empties `staging/spill/`, and the
/// work that read a file there fetches again instead of failing.
@Suite(.scratchDirectory)
struct ResumableWorkSystemTests {
    /// The agent signs a new device of a user in four rooms in (the agent never bootstraps), so its skeleton leaves a
    /// pending plan row for each room; an app takes over and its bootstrap job's chunk request (a `/sync` without
    /// `since`) is held at the server; the app dies there (abandoned, as a killed process: its held request closes)
    /// and the agent acquires with the next generation, which empties the spill folder; the next app's job finds the
    /// chunk's rooms pending again and applies them: once the rig settled, every plan row is done, every room has full
    /// state, and that app sent a chunk request of its own after the one that died with the first.
    @Test
    func bootstrapChunkInterruptedByAcquisitionReRunsFromPending() async throws {
        try await HostRig.with(named: "resumable-bootstrap") { rig in
            // Arrange
            IdleServer.answer(rig.server)
            let user = try rig.model.registerUser("bootstrap")
            let joiner = try InProcessPeer(connection: rig.server, account: user)
            let creator = try InProcessPeer(connection: rig.server, account: try rig.model.registerUser("creator"))
            var rooms: [RoomId] = []
            for _ in 0..<4 {
                let room = try await creator.createRoom(inviting: [user.userId], encrypted: false)
                try await joiner.join(room)
                rooms.append(room)
            }
            let device = try rig.model.addDevice(for: user)
            let agent = try await rig.launch(.agent)
            let provisioned = try await agent.command(
                "provision",
                [
                    "user": .string(device.userId.rawValue), "device": .string(device.deviceId.rawValue),
                    "accessToken": .string(device.accessToken.revealForAuthorizationHeader()), "homeserver": .string(HostRig.homeserver),
                ])
            let account = try provisioned.decode(AccountKey.self, at: "account")
            let first = try await agent.waitForOwning(account)
            try await rig.time.settle()
            let pendingUnderTheAgent = try await Self.planStates(of: account, through: agent)
            let chunk = RequestPattern.sync
            rig.server.hold(chunk) { $0.queryValue("since") == nil }
            let interrupted = try await rig.launch(.app)
            let interruptedGeneration = try await interrupted.waitForOwning(account, after: first)
            try await rig.time.settle()
            let heldChunks = rig.server.parked.filter { chunk.matches($0.request) && $0.request.queryValue("since") == nil }.count

            // Act
            try await interrupted.abandon()
            let second = try await agent.waitForOwning(account, after: interruptedGeneration)
            rig.server.release(chunk)
            try await rig.time.settle()
            let chunksBeforeTheResume = Self.syncsWithoutSince(in: rig.server.exchanges)
            let resumed = try await rig.launch(.app)
            _ = try await resumed.waitForOwning(account, after: second)
            try await rig.time.settle()
            let states = try await Self.planStates(of: account, through: resumed)
            var coverages: [String] = []
            for room in rooms {
                coverages.append(try await resumed.probe("room", account: account, room: room).decode(String.self, at: "coverage"))
            }
            let chunksOfTheResume = Self.syncsWithoutSince(in: rig.server.exchanges) - chunksBeforeTheResume

            // Assert
            #expect(pendingUnderTheAgent.count == rooms.count)
            #expect(!pendingUnderTheAgent.contains(3))
            #expect(heldChunks == 1)
            #expect(second == interruptedGeneration + 1)
            #expect(states.count == rooms.count)
            #expect(states.allSatisfy { $0 == 3 })
            #expect(coverages.count == rooms.count)
            #expect(coverages.allSatisfy { $0.hasSuffix("|2") })
            #expect(chunksOfTheResume >= 1)
        }
    }

    /// The bootstrap plan's row states of `account` by priority, as `host` reads them (`3` is done).
    private static func planStates(of account: AccountKey, through host: some HostEndpoint) async throws -> [Int64] {
        try await host.probe("bootstrapPlan", account: account).decode([Int64].self, at: "states")
    }

    /// How many `/sync`s without `since` the server received among `exchanges`.
    private static func syncsWithoutSince(in exchanges: [ServerExchange]) -> Int {
        exchanges.filter { RequestPattern.sync.matches($0.request) && $0.request.queryValue("since") == nil }.count
    }
}
