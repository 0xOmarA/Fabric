import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestHarness
import FabricWork
import Foundation
import Testing

/// A press of Create Identity never replaces an identity that exists (EI 1.28: the bootstrap is only for an account with
/// no master key; only the reset replaces one), against tuwunel through the scenario's sender. A real-window check on
/// build 11 saw the silent set-up's retry publish an identity while a pressed Create Identity waited, and the press then
/// ask for the password, which answered would have replaced the identity just made.
extension IdentityOperationTests {
    /// The silent set-up's run publishes this device's identity first; the press that waited then finds it before its
    /// upload: it uploads nothing, ends as done, asks for no password, and the identity the server publishes is the silent
    /// set-up's, which this device holds.
    @Test
    func aPressAfterTheSilentSetUpSucceededKeepsItsIdentity() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let silent = try await scenario.device.perform(try PreparedIdentityOperation.bootstrapCrossSigning())
            let made = try await scenario.checker.check(keys: []).master
            let uploadsBefore = scenario.device.sender.requests.filter { $0.operation == .uploadCrossSigningKeys }.count

            // Act
            let press = try await scenario.device.perform(try PreparedIdentityOperation.bootstrapCrossSigning())
            let challenge = try await scenario.device.challenge(of: press.id)
            let published = try await scenario.checker.check(keys: []).master
            let held = try await Self.heldMaster(scenario)
            let uploadsAfter = scenario.device.sender.requests.filter { $0.operation == .uploadCrossSigningKeys }.count

            // Assert
            #expect(silent.outcome == .succeeded)
            #expect(uploadsAfter == uploadsBefore, "the press uploaded an identity over the one there")
            #expect(challenge == nil)
            #expect(try await scenario.device.status(press.id) == .ended(.succeeded))
            #expect(published == made)
            #expect(held == made)
        }
    }

    /// The reverse order: the press publishes first, and the silent set-up's retry, which was waiting, then finds that
    /// identity before its upload: it uploads nothing and ends as done, and the press's identity stands.
    @Test
    func theSilentSetUpsRetryAfterAPressKeepsThePressesIdentity() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let press = try await scenario.device.perform(try PreparedIdentityOperation.bootstrapCrossSigning())
            let made = try await scenario.checker.check(keys: []).master
            let uploadsBefore = scenario.device.sender.requests.filter { $0.operation == .uploadCrossSigningKeys }.count

            // Act
            let retry = try await scenario.device.perform(try PreparedIdentityOperation.bootstrapCrossSigning())
            let published = try await scenario.checker.check(keys: []).master
            let uploadsAfter = scenario.device.sender.requests.filter { $0.operation == .uploadCrossSigningKeys }.count

            // Assert
            #expect(press.outcome == .succeeded)
            #expect(try await scenario.device.status(retry.id) == .ended(.succeeded))
            #expect(uploadsAfter == uploadsBefore, "the retry uploaded an identity over the one there")
            #expect(published == made)
        }
    }

    /// Another of the account's devices publishes an identity just before the press uploads its own: the server asks the
    /// press for the password, as it does before replacing keys, and the press reads the account's keys again instead of
    /// asking; it ends with that identity standing, and the identity the server publishes is unchanged, even after the
    /// password is given to anything still waiting.
    @Test
    func aPressFindingAnotherDevicesIdentityNeverReplacesIt() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let sender = scenario.device.sender
            let other = Recorded<DriverReset>()
            sender.before(RequestMatch(.uploadCrossSigningKeys)) {
                other.record(try DriverReset(try await scenario.driver.send("full_reset", ["mode": "merge"])))
            }

            // Act
            let press = try await scenario.device.perform(try PreparedIdentityOperation.bootstrapCrossSigning())
            if try await scenario.device.challenge(of: press.id) != nil {
                _ = try await scenario.device.answer(press.id, password: scenario.alice.password)
            }
            let published = try await scenario.checker.check(keys: []).master

            // Assert
            let reset = try #require(other.first)
            #expect(try await scenario.device.status(press.id) == .ended(.concurrentReset))
            #expect(published == reset.master)
        }
    }
}
