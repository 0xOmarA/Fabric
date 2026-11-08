import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `fixture_step` (agent access 7, 7.4) through the production composition serving the fixture catalog: the call
/// answers with an operation waiting for its Fabric-side step, and the step the agent stored is the fixture's own: its
/// template with the client, account and word-count slots, the Person and Conversation rows the call named, and the
/// prepared message shown on the sheet only when the call asked for it. Nothing is sent while the step waits. What an
/// allowed or withdrawn step then does is the operation scenario tests' (`GetOperationToolTests`,
/// `CancelOperationToolTests`), and the generic tests run its case below, whose `.message` probe sees the one message
/// an allowed call sends.
@Suite(.scratchDirectory, .serialized)
struct FixtureStepToolTests {
    /// Two calls into a scratch room naming carol, one with `preview` and one without, each wait for one step; both
    /// steps carry the fixture's template, slots and rows, the first shows the prepared message and the second hides it,
    /// and no state-changing request leaves while they wait.
    @Test func stepNamesItsRowsAndShowsThePreparedMessageOnlyWhenAsked() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let room = try kit.scratchRoom()
            let person = kit.world.carol.userID
            let mark = try await kit.requestMark()

            // Act
            var states: [String] = []
            for preview in [true, false] {
                let answer = try await client.callTool(
                    "fixture_step",
                    arguments: ["conversation": .string(room.rawValue), "person": .string(person.rawValue), "preview": .bool(preview), "wait_seconds": 0])
                states.append(try answer.member("structured").decode(String.self, at: "state"))
            }
            try await kit.settle()
            let posted = try kit.postedSteps()
            let steps = try await kit.agent.command("probe", ["probe": "accessSteps", "account": .string(kit.world.alice.key.rawValue)])
                .member("steps").elements()
            let requests = try await kit.stateChangingRequests(since: mark)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(states == ["waiting", "waiting"])
            #expect(posted.count == 2)
            #expect(try steps.map { try $0.decode(String.self, at: "step") } == posted)
            #expect(try steps.map { try $0.member("body").decode(String.self, at: "prepared_command") } == ["shown", "hidden"])
            for step in steps {
                let body = try step.member("body")
                #expect(try body.decode(String.self, at: "kind") == "fixture_step")
                #expect(try body.decode(String.self, at: "template") == "{client} wants to send a message for {account} ({count} words).")
                #expect(try FixtureStepSheet.slots(of: body) == ["client", "account", "count=3"])
                #expect(try FixtureStepSheet.rows(of: body) == ["person=\(person.rawValue)", "conversation=\(room.rawValue)"])
                #expect(try step.member("prepared").decode(String.self, at: "kind") == "sync.sendRoomEvent")
            }
            #expect(requests == [])
        }
    }
}

/// What the generic tests need to call `fixture_step` (agent access 17.4): a scratch room with bob, and the `.message`
/// probe, which sees the one fixture message an allowed call sends there.
extension FixtureStepToolTests: ToolCaseProvider {
    /// The case.
    static let toolCase = ToolCase("fixture_step", arguments: ["conversation": .room(.scratch), "person": .person(.bob)], effect: .message(in: .scratch))
}

/// A stored `fixture_step` body as the `accessSteps` probe returns it, read as text a failure message shows.
enum FixtureStepSheet {
    /// Each slot as `name` or `name=value`, in the template's order.
    static func slots(of body: JSONView) throws -> [String] {
        try body.member("slots").elements().map { slot in
            let name = try slot.decode(String.self, at: "slot")
            guard let value = try? slot.decode(Int64.self, at: "value") else {
                return name
            }
            return "\(name)=\(value)"
        }
    }

    /// Each row as `label=identifier`, in the sheet's order.
    static func rows(of body: JSONView) throws -> [String] {
        try body.member("rows").elements().map { row in
            let label = try row.decode(String.self, at: "label")
            let value = try row.member("value")
            let identifier = (try? value.decode(String.self, at: "user")) ?? (try? value.decode(String.self, at: "room")) ?? "?"
            return "\(label)=\(identifier)"
        }
    }
}
