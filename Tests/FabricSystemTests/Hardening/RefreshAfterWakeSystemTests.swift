import FabricAPI
@testable import FabricHostKit
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import Testing

/// The proactive token refresh across a sleep (EI 1.10's quiet moments; R2-PERFORMANCE-06): the refresh at half the
/// token's lifetime waits for the first sync segment of the lease or of the last wake, and the owner hears of that
/// segment after every wake, not only once per lease. A production agent composed in the test process (`HostRig`) owns
/// an account with a 5-minute access token and a refresh token against `MemoryHomeserver`, whose long polls are
/// answered empty at their 30 s timeout and whose refresh endpoint answers a new pair with the same lifetime.
@Suite(.scratchDirectory)
struct RefreshAfterWakeSystemTests {
    /// The Mac sleeps right after the agent's first sync and wakes 60 s later, before the token is due. A poll answered
    /// after the wake commits the wake's first segment, so at half the lifetime, 150 s after the sign-in, the owner
    /// refreshes, once, and arms the next refresh 150 s on: the refresh fired at its due instant and not at a later
    /// segment. An owner that heard of the lease's first segment only would wait after the wake for a segment it never
    /// hears of, with no deadline, and send no refresh until the server rejected the token.
    @Test
    func aWakeBeforeTheTokenIsDueStillRefreshesItAtHalfItsLifetime() async throws {
        try await HostRig.with(named: "refresh-after-wake") { rig in
            // Arrange
            IdleServer.answer(rig.server)
            let agent = try await rig.launch(.agent)
            let account = try await IdleTokens.signIn("alice", through: agent, rig: rig)
            IdleTokens.answerRefreshes(of: account, at: rig.server)
            _ = try await agent.waitForOwning(account.key)
            try await rig.time.settle()
            try await agent.command("sleep")
            try await rig.time.advance(by: .seconds(60))
            try await agent.command("wake")
            try await rig.time.settle()
            let mark = rig.server.exchanges.count

            // Act
            try await rig.time.advance(by: .seconds(90))

            // Assert
            let refresh = RequestPattern(.post, "/_matrix/client/v3/refresh")
            #expect(rig.server.exchanges.prefix(mark).filter { refresh.matches($0.request) }.isEmpty)
            #expect(rig.server.exchanges.dropFirst(mark).filter { refresh.matches($0.request) }.count == 1)
            #expect(MemberResidue.sleepers(of: agent.time).contains("refreshTimer.loop.deadline on continuous in 150.0 seconds"))
            #expect(rig.time.violations == [])
        }
    }
}
