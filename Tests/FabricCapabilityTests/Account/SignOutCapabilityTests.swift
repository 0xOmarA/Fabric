import FabricAccount
import FabricAppRole
import FabricCore
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestStore
import FabricUI
import Foundation
import Testing

/// Sign out through the app as it ships (PLAN W15.2; trace row CAP-sign-out): Settings › Account Information's Sign
/// Out…, asked and confirmed, against tuwunel and a nio Bob. The oracles are tuwunel's device list and its answer to the
/// app's own access tokens, the devices nio's key query would encrypt for, and, for the privacy half, what the Mac keeps
/// of the account: its Keychain items and its folder under the data root.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SignOutCapabilityTests {
    /// Alice signs in, so tuwunel lists the app's device and nio's key query returns its keys, and the Mac holds her
    /// account's Keychain items and folder. She presses Sign Out… and confirms the question once: the window returns to
    /// the sign-in form, tuwunel no longer lists the device and refuses every token the app used, nio's key query no
    /// longer returns the device, and nothing of the account is left on the Mac: no Keychain item names it and its
    /// folder under the data root is gone.
    @Test func signOutFromSettingsEndsTheDeviceAtTuwunelAndNio() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            let session = try await app.signIn(alice)
            let device = session.surface.account.deviceId
            let key = session.surface.account.key
            let folder = app.mac.paths.account(key).directory
            let secretsBefore = Self.items(naming: key, in: app.mac.keychain)
            let folderBefore = FileManager.default.fileExists(atPath: folder.path(percentEncoded: false))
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
            let keychain = app.mac.keychain
            try await app.settle("the account's secrets and folder gone from the Mac") {
                Self.items(naming: key, in: keychain).isEmpty && !FileManager.default.fileExists(atPath: folder.path(percentEncoded: false))
            }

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
            #expect(!secretsBefore.isEmpty)
            #expect(folderBefore)
            #expect(Self.items(naming: key, in: app.mac.keychain).isEmpty)
            #expect(!FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)))
        }
    }

    /// The Keychain items that name the account `key`, by their service or account attribute.
    static func items(naming key: AccountKey, in keychain: MemoryKeychain) -> [MemoryKeychainItem] {
        keychain.items.filter { $0.account.contains(key.rawValue) || $0.service.contains(key.rawValue) }
    }
}
