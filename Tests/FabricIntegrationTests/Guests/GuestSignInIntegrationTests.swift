import FabricAccount
import FabricCore
import FabricJSON
import FabricRuntime
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Testing

/// Guest sign-in through the production sign-in composition (owner decision 13; EI 1.36, 1.9) follows the server: it is
/// offered only where `/versions` advertises v1.2 or later.
@Suite(.serialized, .scratchDirectory)
struct GuestSignInIntegrationTests {
    /// With `/versions` rewritten to advertise only v1.1 the options offer no guest sign-in, `continueAsGuest` changes
    /// nothing and no `kind=guest` request is sent (the methods page's registration probe, `POST /register` without a
    /// `kind`, still goes out).
    @Test func guestSignInIsNotOfferedBelowVersionOnePointTwo() async throws {
        try await GuestScenario.with(InstanceVariant(suite: "guests", guests: .allowed)) { scenario in
            // Arrange
            try await scenario.proxy.addRule(ProxyMatch(path: "^/_matrix/client/versions$"), .rewrite([.set(path: "versions", value: ["v1.1"])]))
            let mark = try await scenario.proxy.logMark()
            let runtime = try scenario.processRuntime()
            let running = Task { await runtime.run() }

            // Act
            let signIn = try await scenario.continueAsGuest(name: "Ada")
            await runtime.quit(.terminating)
            await running.value
            let registrations = try await scenario.proxy.log(since: mark).filter {
                $0.path == "/_matrix/client/v3/register" && $0.query["kind"] == "guest"
            }
            let rows = try await scenario.registry.accounts()

            // Assert
            #expect(signIn.options?.guest == false)
            #expect(signIn.account == nil)
            #expect(Self.isChoosing(signIn.end), "\(signIn.end)")
            #expect(registrations.isEmpty)
            #expect(rows.isEmpty)
        }
    }

    /// Whether the sheet shows the methods.
    private static func isChoosing(_ state: SignInState) -> Bool {
        if case .choosing = state {
            return true
        }
        return false
    }
}
