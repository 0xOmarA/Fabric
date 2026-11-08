import FabricCore
import FabricJSON
import FabricTestHarness

/// One `fixture_step` call in a scenario's plain room (agent access 7.4), the shared start of the operation scenario
/// tests of `get_operation` and `cancel_operation` (15.15, 15.16): the call answers with an operation waiting for its
/// Fabric-side step, and the step the agent posted a `fab1.a.step` notice for. Until W12.8's `send_message` and
/// `message_person`, an allowed `fixture_step` is the command tool whose operation is a queued message send.
struct FixtureStepRun: Sendable {
    /// The operation's handle.
    let operation: String
    /// The call's report.
    let report: JSONView
    /// The step's id in hex.
    let step: String

    /// Calls `fixture_step` through `client` and settles, so the step row and its notice exist.
    static func start(_ kit: MCPScenario, through client: MCPClientPeer) async throws -> FixtureStepRun {
        let answer = try await client.callTool(
            "fixture_step",
            arguments: ["conversation": .string(kit.world.plainRoom.rawValue), "person": .string(kit.world.bob.userID.rawValue), "wait_seconds": 0])
        guard let report = try? answer.member("structured"), (try? report.decode(String.self, at: "state")) == "waiting" else {
            throw FixtureStepRunFailure.notWaiting(ToolCallAnswer(answer).leadingCode)
        }
        try await kit.settle()
        let steps = try kit.postedSteps()
        guard steps.count == 1, let step = steps.first else {
            throw FixtureStepRunFailure.stepsPosted(steps.count)
        }
        return FixtureStepRun(operation: try report.decode(String.self, at: "operation"), report: report, step: step)
    }

    /// The operation's report as `get_operation` reads it for `client`.
    func read(through client: MCPClientPeer) async throws -> JSONView {
        try await client.callTool("get_operation", arguments: ["operation": .string(operation)])
    }

    /// The fixture message's events in the plain room, as bob reads the room at the server.
    static func messages(_ kit: MCPScenario) async throws -> [String] {
        try await kit.rig.messages(in: kit.world.plainRoom, as: kit.world.bob).filter { $0.body == "Fixture step message" }.map(\.event)
    }
}

/// Why a `fixture_step` run could not start.
enum FixtureStepRunFailure: Error, Equatable {
    /// The call did not answer with a waiting operation; the error code it led with instead.
    case notWaiting(String)
    /// Not exactly one step notice was posted; how many were.
    case stepsPosted(Int)
}
