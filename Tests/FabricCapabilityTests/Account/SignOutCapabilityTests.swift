import FabricAccount
import FabricAppRole
import FabricCore
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Sign out through the app as it ships (PLAN W15.2; trace row CAP-sign-out): Settings › Account Information's Sign
/// Out…, asked and confirmed, against tuwunel and a nio Bob. The oracles are tuwunel's device list and its answer to the
/// app's own access tokens, and the devices nio's key query would encrypt for.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SignOutCapabilityTests {
    /// Alice signs in, so tuwunel lists the app's device and nio's key query returns its keys. She presses Sign Out… and
    /// confirms the question once: the window returns to the sign-in form, tuwunel no longer lists the device and
    /// refuses every token the app used, and nio's key query no longer returns the device.
    @Test func signOutFromSettingsEndsTheDeviceAtTuwunelAndNio() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            let session = try await app.signIn(alice)
            let device = session.surface.account.deviceId
            try await app.open(room)
            let devicesBefore = try await scenario.server.devices(of: alice)
            let keyedBefore = try await bob.keyedDevices(of: alice.userID)
            let tokens = try await scenario.server.tokensSeen(through: app.listener)
            let form = try await app.openAccountInformation()
            try await app.settle("Sign Out… offered") { form.facts.signOut }

            // Act
            await app.perform(.signOut, on: form)
            let composition = app.composition
            try await app.settle("the sign-in form after signing out") { composition.window?.session == nil && composition.signIn != nil }

            // Assert
            let devicesAfter = try await scenario.server.devices(of: alice)
            let keyedAfter = try await bob.keyedDevices(of: alice.userID)
            var standings: [CapabilityTokenStanding] = []
            for token in tokens {
                standings.append(try await scenario.server.whoami(token: token))
            }
            #expect(devicesBefore.contains(device))
            #expect(keyedBefore.contains(device.rawValue))
            #expect(app.prompts.confirmations.count == 1)
            #expect(!tokens.isEmpty)
            #expect(devicesAfter == devicesBefore.subtracting([device]))
            #expect(!keyedAfter.contains(device.rawValue))
            #expect(standings == Array(repeating: .refused(status: 401, errcode: "M_UNKNOWN_TOKEN"), count: tokens.count))
        }
    }
}
