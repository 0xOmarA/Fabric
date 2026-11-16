import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// AA-B3 (agent access 14) as a counted test in the test process (`HostRig`, the production `HostMember` on the manual
/// clocks, so the clocks' sleepers read by label): what pending waits cost an idle agent is read as its sleepers, never
/// as CPU, which `AgentAccessReportTests` reports (`access.waiting`).
@Suite(.scratchDirectory, .serialized)
struct AgentAccessWaitCountTests {
    /// AA-B3 `pendingWaitsWakeOnlyForTheirDeadlinesAndKeepAlives`, as built: with the agent owning alice's account and
    /// four approved clients connected through the shipped relay, each client's `wait_for_events` with a progress token
    /// adds exactly one sleeper to the agent's clocks, its deadline 50 seconds away, and nothing else; advanced to
    /// exactly that deadline the four answer `timeout` with no event and no progress written, and the agent's sleepers
    /// are by label the ones it had before the waits. No keep-alive is written: none is built (the 25-second progress
    /// keep-alive of 8.5 is for waits past the stdio idle limit, which only a Claude Code client may ask for once AA-P9
    /// has run).
    @Test func pendingWaitsWakeOnlyForTheirDeadlines() async throws {
        try await HostRig.with(named: "pending-waits") { rig in
            // Arrange
            let run = try await ConnectedIdleRun.start(rig)
            let clients = try await run.connectApproved()
            rig.time.stimulus()
            try await Self.fence(clients)
            try await rig.time.settle()
            let before = MemberResidue.sleepers(of: run.agent.time).sorted()

            // Act
            var calls: [MCPBackgroundCall] = []
            rig.time.stimulus()
            for client in clients {
                calls.append(try await client.startCall("wait_for_events", arguments: ["timeout_seconds": 50]))
            }
            try await Self.fence(clients)
            try await rig.time.settle()
            let waiting = MemberResidue.sleepers(of: run.agent.time).sorted()
            try await rig.time.advance(by: .seconds(50))
            var answers: [JSONView] = []
            for call in calls {
                answers.append(try await call.finish())
            }
            try await rig.time.settle()
            let after = MemberResidue.sleepers(of: run.agent.time).sorted()
            rig.time.stimulus()
            for client in clients {
                try await client.disconnect()
                await client.stop()
            }

            // Assert
            let added = Self.difference(waiting, minus: before)
            #expect(added.count == 4, "\(added)")
            #expect(Set(added).count == 1, "\(added)")
            #expect(added.allSatisfy { $0.hasSuffix(" in \(Duration.seconds(50))") }, "\(added)")
            #expect(Self.difference(before, minus: waiting) == [])
            #expect(try answers.map { try $0.member("structured").decode(String.self, at: "outcome") } == Array(repeating: "timeout", count: 4))
            #expect(try answers.map { try $0.member("structured").member("events").elements().count } == [0, 0, 0, 0])
            #expect(answers.map { ((try? $0.member("progress").elements()) ?? []).count } == [0, 0, 0, 0])
            #expect(Self.labels(after) == Self.labels(before))
        }
    }

    /// One answered call on each of `clients`' connections: a connection's lines reach the agent in order, so once it
    /// answered, the agent has read every line the client wrote before it (its wait among them), and a settle of the rig
    /// then sees the work they started. The relays are processes outside the rig, which a settle alone cannot wait for.
    static func fence(_ clients: [MCPClientPeer]) async throws {
        for client in clients {
            _ = try await client.callTool("wait_for_events", arguments: ["timeout_seconds": 0])
        }
    }

    /// `lhs` without one of each entry of `rhs`, as multisets.
    static func difference(_ lhs: [String], minus rhs: [String]) -> [String] {
        var left = lhs
        for entry in rhs {
            if let index = left.firstIndex(of: entry) {
                left.remove(at: index)
            }
        }
        return left
    }

    /// The sleepers' labels and clocks without their distances, sorted: two readings an advance apart compare equal
    /// when the same tasks sleep, whatever phase their schedules reached.
    static func labels(_ sleepers: [String]) -> [String] {
        sleepers.map { $0.components(separatedBy: " in ").first ?? $0 }.sorted()
    }
}
