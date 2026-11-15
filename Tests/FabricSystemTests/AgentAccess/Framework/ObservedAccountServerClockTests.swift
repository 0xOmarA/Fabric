import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// Agent access keeps a homeserver clock for an account the agent does not own (agent access 4.7, 11, 12.1; backbone
/// 3.7; CR-W12-114, reported by W12.7f): alice signs in through the app before the agent host starts, so the agent never
/// owns her account and none of her account's responses reaches it, as in production while the app runs. Its process
/// reads her homeserver's `Date` itself, so a command of a class with a daily quota is charged on her homeserver's day
/// and its step is stored, and the step's expiry and the call's activity time are read on that one clock. Without it
/// the clock is unknown: the quota refuses the call as `rate_limited`, no step is stored and the activity row has no
/// time.
@Suite(.scratchDirectory, .serialized)
struct ObservedAccountServerClockTests {
    /// `fixture_step` (the `send` class, 1,000 a day) into a scratch room while the app owns alice's account: the call
    /// answers its waiting operation, the agent stored one step, the call's activity row (`asked`: it waits for the
    /// user's approval) is dated, and the step expires exactly 24 hours after that time on the same clock (4.7), with
    /// the agent never having owned the account.
    @Test func quotaChargedCommandRunsWhileTheAppOwnsTheAccount() async throws {
        try await MCPScenario.with(owner: .app, catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let room = try kit.scratchRoom()
            let alice = kit.world.alice.key

            // Act
            let answer = try await client.callTool(
                "fixture_step",
                arguments: [
                    "conversation": .string(room.rawValue), "person": .string(kit.world.bob.userID.rawValue), "preview": false, "wait_seconds": 0,
                ])
            try await kit.settle()
            let steps = try await kit.agent.command("probe", ["probe": "accessSteps", "account": .string(alice.rawValue)]).member("steps").elements()
            let rows = try await kit.agent.command("probe", ["probe": "agentActivity"]).member("rows").elements().filter { row in
                (try? row.decode(String.self, at: "tool")) == "fixture_step"
            }
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(ToolCallAnswer(answer).isError == false)
            #expect((try? answer.member("structured").decode(String.self, at: "state")) == "waiting")
            let outcomes: [String?] = rows.map { try? $0.decode(String.self, at: "outcome") }
            let at: Int64? = rows.first.flatMap { try? $0.decode(Int64.self, at: "at") }
            let expiresAt: Int64? = steps.first.flatMap { try? $0.decode(Int64.self, at: "expiresAt") }
            #expect(steps.count == 1)
            #expect(outcomes == ["asked"])
            #expect(at != nil)
            #expect(expiresAt.flatMap { expiry in at.map { expiry - $0 } } == Self.stepLifetime)
            #expect(!kit.agent.ownership(of: alice).map(\.state).contains("owning"))
        }
    }

    /// A step's lifetime in milliseconds of the homeserver's clock (4.7: 24 hours).
    static let stepLifetime: Int64 = 24 * 60 * 60 * 1_000
}
