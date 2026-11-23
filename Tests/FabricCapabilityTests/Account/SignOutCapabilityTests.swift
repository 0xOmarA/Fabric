import AppKit
import FabricComponents
import FabricAccount
import FabricAppRole
import FabricCore
import FabricSQLite
import FabricTestHarness
import FabricTestScratch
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

    /// Alice signs in, opens a room where Bob's image is shown and opens it in Quick Look, so the app reads her store
    /// and its log, her inbox and the image in her media cache. She signs out from Settings: once her folder and her
    /// cache folder are gone, the app (this process; no agent is started) holds no descriptor on any file of the account,
    /// under its folders or the tombstones the wipe renamed them to, so nothing of the wiped account stays readable or
    /// keeps its blocks while the app runs on. It runs in either build: the descriptors are read from the process
    /// (`OpenFiles`); only the failure message's list of the connections still open and who opened them comes from
    /// FabricSQLite's ledger, which exists in debug builds only (`openConnections(onFilesContaining:)`).
    @Test func signOutLeavesNoDescriptorOnTheAccountsFilesWhileTheAppRuns() async throws {
        Self.recordConnections(true)
        defer { Self.recordConnections(false) }
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob", extensions: CapabilityServer.mediaExtensions)
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Photos", members: [alice])
            let app = try await scenario.launchApp()
            let key = try await app.signIn(alice).surface.account.key
            let paths = app.mac.paths.account(key)
            try await app.open(room)
            let url = try await bob.uploadMedia(at: try MediaCapabilityTests.write(MediaCapabilityTests.picture, named: "sunrise.png"), contentType: "image/png")
            let sent = try await bob.sendMedia(
                CapabilityMediaMessage(
                    messageType: "m.image", name: "sunrise.png", url: url, mimeType: "image/png", size: Int64(MediaCapabilityTests.picture.count), width: 3,
                    height: 2),
                to: room)
            try await app.settle("Bob's image in Alice's timeline") { (try? app.shownMedia().contains { $0.event == sent }) == true }
            try await app.openMedia(sent)
            try await Self.settleViewer(app)
            let cached = app.cachedFiles(holding: MediaCapabilityTests.picture)
            let heldWhileSignedIn = try OpenFiles.named(containing: key.rawValue)

            // Act
            try await Self.signOut(app)
            try await app.settle("the account's folder and cache folder gone from the Mac") {
                !FileManager.default.fileExists(atPath: paths.directory.path(percentEncoded: false))
                    && !FileManager.default.fileExists(atPath: paths.cacheDirectory.path(percentEncoded: false))
            }
            let heldAfterTheWipe = try OpenFiles.named(containing: key.rawValue)
            let windowParts = try app.window.partsHoldingAnotherSession
            let viewerAfter = MediaViewer.showing(in: try app.window.window)

            // Assert
            #expect(!cached.isEmpty)
            #expect(heldWhileSignedIn.contains { $0.hasSuffix("/store.sqlite") }, "held while signed in: \(heldWhileSignedIn)")
            #expect(windowParts.isEmpty, "the window's parts still holding the departed session: \(windowParts)")
            #expect(viewerAfter == nil, "the media viewer stayed open after the account left")
            #expect(
                heldAfterTheWipe.isEmpty,
                """
                held after the wipe: \(heldAfterTheWipe); the connections still open and who opened them: \
                \(Self.openConnections(onFilesContaining: key.rawValue)); the window's parts holding the departed session: \(windowParts)
                """)
        }
    }

    /// Alice signs out and signs in again to the same account on the same Mac: the account comes back under a new key
    /// with a folder of its own, and the old key is not registered again. A process that let go of the old key for good
    /// when it logged out (`ProcessAccess.forget(_:)`) therefore never refuses the account that came back.
    @Test func signingInAgainAfterSigningOutRegistersTheAccountUnderANewKey() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            let first = try await app.signIn(alice).surface.account.key
            let firstFolder = app.mac.paths.account(first).directory
            try await Self.signOut(app)
            try await app.settle("the first key's folder gone from the Mac") { !FileManager.default.fileExists(atPath: firstFolder.path(percentEncoded: false)) }

            // Act
            let second = try await app.signIn(alice).surface.account.key
            let registered = try await #require(app.composition.process).registry.accounts().map(\.key)

            // Assert
            #expect(second != first)
            #expect(registered == [second])
            #expect(FileManager.default.fileExists(atPath: app.mac.paths.account(second).directory.path(percentEncoded: false)))
        }
    }

    /// Waits until the open image's original shows in the window's media viewer (DESIGN.md C71).
    private static func settleViewer(_ app: CapabilityApp) async throws {
        let window = try app.window.window
        try await app.settle("the image's original in the viewer") { MediaViewer.showing(in: window)?.view.showsOriginal == true }
    }

    /// Signs out from Settings › Account Information and waits for the sign-in form, keeping nothing of the form.
    private static func signOut(_ app: CapabilityApp) async throws {
        let form = try await app.openAccountInformation()
        try await app.settle("Sign Out… offered") { form.facts.signOut }
        await app.perform(.signOut, on: form)
        let composition = app.composition
        try await app.settle("the sign-in form after signing out") { composition.window?.session == nil && composition.signIn != nil }
    }

    /// The Keychain items that name the account `key`, by their service or account attribute.
    static func items(naming key: AccountKey, in keychain: MemoryKeychain) -> [MemoryKeychainItem] {
        keychain.items.filter { $0.account.contains(key.rawValue) || $0.service.contains(key.rawValue) }
    }

    /// Turns FabricSQLite's ledger of open connections on or off; a release build has no ledger, so nothing is recorded.
    private static func recordConnections(_ on: Bool) {
        #if DEBUG
            OpenConnectionLedger.record(on)
        #endif
    }

    /// The connections the ledger holds open on files whose path contains `text`, with who opened them, for a failure
    /// message; in a release build, why there is no list.
    private static func openConnections(onFilesContaining text: String) -> String {
        #if DEBUG
            "\(OpenConnectionLedger.open(onFilesContaining: text))"
        #else
            "not recorded: FabricSQLite keeps its ledger of open connections in debug builds only"
        #endif
    }
}
