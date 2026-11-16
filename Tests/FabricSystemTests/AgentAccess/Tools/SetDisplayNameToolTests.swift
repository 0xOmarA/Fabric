import FabricCore
import FabricJSON
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestStore
import Testing

/// `set_display_name` (agent access 15.13) through the production composition, the shipped relay and the official MCP
/// SDK: the new name reaches the server's profile and alice's member events, as bob reads them, and the same call again
/// is `already_done` with nothing sent.
@Suite(.scratchDirectory, .serialized)
struct SetDisplayNameToolTests {
    /// The call succeeds with the new name, waiting for its operation's end; bob reads it in alice's profile and in her
    /// member event of the room they share; the second call answers `already_done` with it, and alice's hosts send
    /// nothing. It runs with each host as the owner (`callWaitingForItsEnd`).
    @Test(arguments: MCPOwner.allCases)
    func setDisplayNameReachesBobThenIsAlreadyDone(owner: MCPOwner) async throws {
        try await MCPScenario.with(owner: owner) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend, asks: .nothing)
            let alice = kit.world.alice.user.userID
            let name = "Alice From The Agent"
            let arguments: JSONObject = ["display_name": .string(name)]

            // Act
            let report = try await kit.callWaitingForItsEnd("set_display_name", arguments, through: client)
            let profile = try await kit.rig.tenant.request(
                RawAdminRequest(method: .get, path: "/_matrix/client/v3/profile/\(alice.rawValue)/displayname"), as: kit.world.bob
            ).requiring(status: 200..<300, path: "profile").document().root.decode(String.self, at: "displayname")
            let member = try await kit.rig.tenant.request(
                RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(kit.world.plainRoom.rawValue)/state/m.room.member/\(alice.rawValue)"),
                as: kit.world.bob
            ).requiring(status: 200..<300, path: "member").document().root.decode(String.self, at: "displayname")
            let mark = try await kit.requestMark()
            let again = try await client.callTool("set_display_name", arguments: arguments.merging(["wait_seconds": 0])).member("structured")
            try await kit.settle()
            let requests = try await kit.stateChangingRequests(since: mark)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try report.decode(String.self, at: "state") == "succeeded")
            #expect(try report.member("outcome").decode(String.self, at: "display_name") == name)
            #expect(profile == name)
            #expect(member == name)
            #expect(try again.decode(Bool.self, at: "already_done"))
            #expect(try again.member("outcome").decode(String.self, at: "display_name") == name)
            #expect(requests.isEmpty)
        }
    }

    /// Once the name is set, the agent's profile lookups are refused (`403`, as a server that limits profile lookups
    /// answers): the same name again is `already_done` from alice's own member events, and alice's hosts send nothing.
    @Test func setDisplayNameFallsBackToTheMemberEventsWhenTheProfileDoesNotAnswer() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let client = try await kit.client(.readAndSend, asks: .nothing)
            let arguments: JSONObject = ["display_name": "Alice Without A Profile"]
            let call = try await kit.callReadingItsNews("set_display_name", arguments, through: client)
            let set = try await kit.report(of: call, through: client)
            let refusal = ReplacementResponse(status: 403, body: .json(["errcode": "M_FORBIDDEN", "error": "Profile lookup is limited"]))
            _ = try await kit.agent.listener.addRule(ProxyMatch(method: .get, path: "^/_matrix/client/v3/profile/"), .replace(refusal, forward: .never))
            let lookups = try await kit.agent.listener.logMark()
            let mark = try await kit.requestMark()

            // Act
            let again = try await client.callTool("set_display_name", arguments: arguments.merging(["wait_seconds": 0])).member("structured")
            try await kit.settle()
            let requests = try await kit.stateChangingRequests(since: mark)
            let refused = try await kit.agent.listener.finishedLog(since: lookups) { $0.path.hasPrefix("/_matrix/client/v3/profile/") && $0.status == 403 }
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try set.decode(String.self, at: "state") == "succeeded")
            #expect(!refused.isEmpty)
            #expect(try again.decode(Bool.self, at: "already_done"))
            #expect(requests.isEmpty)
        }
    }
}

/// What the generic tests need to call `set_display_name` (agent access 17.4): a name no world account has.
extension SetDisplayNameToolTests: ToolCaseProvider {
    /// The name.
    static let toolCase = ToolCase("set_display_name", arguments: ["display_name": .literal("Generic Case Name")])
}

/// `OwnDisplayNames`' leak probe, half of its registration (agent access 4.10, 17.4): it names no room, and its one
/// count is how many of the names asked every joined room the grant shows has, which the leak world compares with the
/// count over its visible rooms, so an answer a hidden room decided shows as a count that includes it.
enum OwnDisplayNamesProbe: LeakProbe, LeakProbeProvider {
    /// The probe is its own provider.
    typealias Probe = OwnDisplayNamesProbe

    /// With no name to ask, it counts none.
    static func observe(_ model: OwnDisplayNames) async throws -> LeakObservation {
        try await observe(model, asking: .none)
    }

    /// How many of the names asked every shown joined room has.
    static func observe(_ model: OwnDisplayNames, asking questions: LeakQuestions) async throws -> LeakObservation {
        var shown: Int64 = 0
        for name in questions.names {
            if try await model.everyJoinedRoomShows(UserText(name)) {
                shown += 1
            }
        }
        return LeakObservation(rooms: [], names: [], members: [], counts: ["namesShownEverywhere": shown])
    }
}
