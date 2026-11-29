import FabricAPI
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import Foundation
import Testing

/// How ownership moves at the two handovers the deleted budget suite timed (backbone 3.3, BB-A2; C11, C52; attacks
/// R3-PERFORMANCE-01, R3-PERFORMANCE-10), checked by their mechanism on a `HostRig`: no member's clock moves while an
/// app that died is replaced, and a yield waits for the response whose body flows to the yielding agent.
@Suite(.scratchDirectory)
struct TakeoverTraceSystemTests {
    /// BB-A2: an agent owns, an app launched on the root takes the account with the next generation, and the agent stands
    /// by on `app.lock` with no timer of the account armed (its clocks hold only the process's own safety pass). The app
    /// dies (its locks are released at that instant, as the kernel releases a dead process's). Once the rig has come to
    /// rest, with no clock moved, the agent owns again with the generation after the app's: the takeover waited on the
    /// lock alone and on no timer or poll. The test waits for the rig to rest, never for an event that may not come
    /// (N28L-31: the earlier form waited for the agent's next owning event and hung on a loaded Mac when it never came),
    /// so an agent that did not take over fails it at once, naming its ownership states and the timers it armed.
    @Test func deadAppIsReplacedByTheStandingAgentWithTheNextGenerationAndNoClockStep() async throws {
        try await HostRig.with(named: "takeover") { rig in
            // Arrange
            let agent = try await rig.launch(.agent)
            let account = try await rig.signIn("takeover", through: agent)
            let first = try await agent.waitForOwning(account.key)
            try await agent.settle()
            let app = try await rig.launch(.app)
            let second = try await app.waitForOwning(account.key, after: first)
            _ = try await agent.waitForLeaseEnd(account.key, generation: first)
            try await rig.time.settle()
            let armedWhileStandingBy = agent.time.sleepers.map { $0.label ?? "untracked" }
            let elapsedAtDeath = rig.time.machineElapsed

            // Act
            try await app.abandon()
            try await rig.time.settle()
            let elapsedAtRest = rig.time.machineElapsed
            let states = agent.ownership(of: account.key)
            let armedAtRest = agent.time.sleepers.map { $0.label ?? "untracked" }

            // Assert
            #expect(second == first + 1)
            #expect(armedWhileStandingBy == ["process.safetyPasses"])
            #expect(elapsedAtRest == elapsedAtDeath)
            #expect(
                states.compactMap(\.generation) == [first, second + 1],
                "the agent after the app died: \(states.map { "\($0.state) \($0.generation.map(String.init) ?? "") \($0.reason ?? "")" }), armed: \(armedAtRest)")
        }
    }

    /// Backbone 3.3: the agent's `/sync` is answered with about 60 KB of room state whose body flows at 1 KB per second
    /// of the server clock; an app is launched while it flows. The app does not own while the body still flows; once the
    /// rig's clocks moved past its last byte, the app owns with the next generation, the body was delivered whole and
    /// once, and the app's sync continued from the position that response gave, so no request repeated its `since`.
    @Test func flowingResponseIsFinishedByTheYieldingAgentAndDeliveredOnce() async throws {
        try await HostRig.with(named: "flowing-yield") { rig in
            // Arrange
            IdleServer.answer(rig.server)
            let user = try rig.model.registerUser("yielding")
            let creatorAccount = try rig.model.registerUser("creator")
            let creator = try InProcessPeer(connection: rig.server, account: creatorAccount)
            let firstDevice = try InProcessPeer(connection: rig.server, account: user)
            let room = try await creator.createRoom(inviting: [user.userId], encrypted: false)
            try await firstDevice.join(room)
            let agent = try await rig.launch(.agent)
            let device = try rig.model.addDevice(for: user)
            let account = try await FlowingState.provision(device, through: agent)
            let first = try await agent.waitForOwning(account)
            try await agent.settle()
            rig.server.pace(.sync, try BodyPacing(firstByte: .seconds(1), bytesPerSecond: Self.bytesPerSecond))
            _ = try await creator.send(text: "before the state", in: room)
            try await agent.settle()
            for index in 0..<Self.stateEvents {
                try await FlowingState.putChild(index, padding: Self.padding, in: room, as: creatorAccount, on: rig.server)
            }
            try await rig.time.advance(by: .seconds(10))
            let app = try await rig.launch(.app)
            try await rig.time.settle()
            let ownedWhileFlowing = app.ownership(of: account).contains { $0.state == "owning" }
            let flowingAtLaunch = rig.server.pacedBodies.map(\.flow)

            // Act
            try await rig.time.advance(by: .seconds(Self.stateEvents * Self.padding / Self.bytesPerSecond + 60))
            let generation = try await app.waitForOwning(account, after: first)
            try await app.settle()
            let bodies = rig.server.pacedBodies
            let paced = try #require(bodies.first)
            let syncs = Self.syncs(of: device, on: rig.server)
            let pacedSince = syncs.first { $0.id == paced.exchange }?.request.queryValue("since")

            // Assert
            #expect(ownedWhileFlowing == false)
            #expect(flowingAtLaunch == [.flowing])
            #expect(generation == first + 1)
            #expect(bodies.count == 1)
            #expect(paced.flow == .completed)
            #expect(paced.delivered == paced.size)
            #expect(paced.size > Self.stateEvents * Self.padding)
            #expect(pacedSince != nil)
            #expect(syncs.filter { $0.request.queryValue("since") == pacedSince }.count == 1)
        }
    }

    /// The state events the flowing body carries: one, put while the agent's paced `/sync` is parked, which it answers.
    static let stateEvents = 1
    /// The padding of each, within the 64 KiB of a Matrix event.
    static let padding = 60_000
    /// How fast the body flows, in bytes per second of the server clock: about a minute for the whole body.
    static let bytesPerSecond = 1_024

    /// `account`'s `/sync` exchanges so far, in arrival order.
    private static func syncs(of account: ModelAccount, on server: MemoryHomeserver) -> [ServerExchange] {
        server.exchanges(matching: RequestPattern(.get, "/_matrix/client/v3/sync", caller: .only(.bearer(account.accessToken))))
    }
}
