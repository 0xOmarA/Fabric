import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Multi-step work that outlives an owner (backbone 2.1, 3.2 step 4; DC 6.5, 6.9; attacks R3-INTEGRITY-06,
/// R3-PERFORMANCE-03, R3-PERFORMANCE-07): acquisition empties `staging/spill/`, and the work that read a file there
/// fetches again instead of failing.
@Suite(.serialized, .scratchDirectory)
struct ResumableWorkSystemTests {

    /// `bootstrapChunkInterruptedByAcquisitionReRunsFromPending`: the agent signs a new device of a user in four rooms
    /// in (the agent never bootstraps); an app takes over and its bootstrap job's chunk request is swallowed at the
    /// server's door; the app is killed and the agent acquires, which empties the spill folder; the next app's job
    /// finds the chunk's rooms pending again and applies them: every plan row is done and every room has full state.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)))
    func bootstrapChunkInterruptedByAcquisitionReRunsFromPending() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let creator = try await scenario.instance.registerUser(prefix: "creator")
            let user = try await scenario.instance.registerUser(prefix: "bootstrap")
            var rooms: [RoomId] = []
            for index in 0..<4 {
                let room = try await scenario.createRoom(named: "bootstrap \(index)", by: creator, inviting: user)
                try await scenario.join(room, user: user)
                rooms.append(room)
            }
            let agent = try await scenario.launch(.agent)
            let account = try await agent.provision(user, homeserver: scenario.homeserver)
            let first = try await agent.waitForOwning(account.key)
            try await eventually("the skeleton is applied with a pending plan", timeout: .seconds(60), interval: .milliseconds(100)) {
                (try? await agent.probe("bootstrapPlan", account: account.key).decode([Int64].self, at: "states").count) ?? 0 >= rooms.count
            }
            try await scenario.proxy.addRule(ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .absent), .blackHole, times: 1)
            let interrupted = try await scenario.launch(.app)
            try await interrupted.waitForOwning(account.key)
            try await eventually("the bootstrap chunk is at the server", timeout: .seconds(60)) {
                try await scenario.proxy.pending().blackHoles >= 1
            }

            // Act
            try await interrupted.kill()
            let second = try await agent.waitForOwning(account.key, after: first)
            let resumed = try await scenario.launch(.app)
            try await resumed.waitForOwning(account.key, after: second)
            try await eventually("the bootstrap completes", timeout: .seconds(120), interval: .milliseconds(200)) {
                let states = try await resumed.probe("bootstrapPlan", account: account.key).decode([Int64].self, at: "states")
                return !states.isEmpty && states.allSatisfy { $0 == 3 }
            }
            var coverages: [String] = []
            for room in rooms {
                coverages.append((try? await resumed.probe("room", account: account.key, room: room).decode(String.self, at: "coverage")) ?? "")
            }

            // Assert
            #expect(coverages.count == rooms.count)
            #expect(coverages.allSatisfy { $0.hasSuffix("|2") })
        }
    }
}
