import AppKit
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The encryption reminders along the window's foot, through the app as it ships against real tuwunel
/// (`end_to_end_encryption.md`: clients "SHOULD encourage users to set up their Secret Storage" and "SHOULD encourage
/// users to cross-sign their devices ... when logging in a new device"; owner decision: explained banners, no first-run
/// pages, nothing blocked). What holds is read from tuwunel and from the app's own security overview; the banner is the
/// view the window's foot shows.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct EncryptionRemindersCapabilityTests {
    /// The owner's first day (row D7): Alice's first Mac set up recovery and a key backup and read Bob's message, then
    /// went. When she signs in on a second Mac, the window shows Verify This Mac (Use Another Device, Use Recovery Key)
    /// at once, and its foot says the Mac isn't verified. Use Recovery Key asks for the key; once she types it, tuwunel
    /// lists the Mac signed by her self-signing key, the page moves on to Get Notified by itself, the reminder goes, and
    /// Bob's message from before the Mac is readable with nothing more done.
    @Test func signingInOnANewMacShowsVerifyThisMacAndTheRecoveryKeyOpensHistory() async throws {
        try await SecurityPeers.run { scenario, peers in
            // Arrange
            let bob = try await peers.person(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Diary", encryption: .encrypted, members: [alice])
            let first = try await scenario.launchApp()
            _ = try await first.signIn(alice, keepingFirstRun: true)
            try await first.settle(identity: "the first Mac verified by its own identity") { $0 == .verified }
            let made = try await first.perform(.setUpRecovery(.randomKey))
            guard case .completed(.recoveryKeyCreated(let shown?)) = made else {
                Issue.record("setting up recovery ended \(made)")
                return
            }
            _ = try await first.perform(.enableBackup)
            try await first.open(room)
            try await bob.sync()
            let before = try await bob.sendText("Before the new Mac", to: room)
            try await first.settle("Bob's message read on the first Mac") { (try? first.shownMessages().contains { $0.event == before }) == true }
            try await first.settle("the room key backed up") { (try? first.securityOverview()?.backup.activity) == .upToDate }
            try await first.quit()

            // Act
            let second = try await scenario.launchApp()
            _ = try await second.signIn(alice, keepingFirstRun: true)
            let window = try second.window
            try await second.settle("Verify This Mac shown after the sign-in") { window.firstRun?.controller?.step == .verify }
            let firstRun = try #require(window.firstRun)
            let pages = try #require(firstRun.controller)
            let methods = pages.page.parts.compactMap { part -> SetupAction? in if case .method(let method) = part { method.action } else { nil } }
            try await second.settle("the unverified Mac's reminder") { second.footBanner?.content.fix == .verifyThisMac }
            await second.act { pages.perform(.verifyWithRecoveryKey) }
            let keyPage = pages.page.title
            await second.act {
                pages.pageView.onEdit(.recoveryKey, shown.revealForRecovery())
                pages.perform(.submitRecoveryKey)
            }
            try await second.settle(identity: "the new Mac verified") { $0 == .verified }
            try await second.settle("first run moved on to Get Notified") { pages.step == .notify }
            try await second.settle("the reminder gone") { second.footBanner == nil }
            await second.act { pages.perform(.skipStep) }
            await second.act { pages.perform(.skipStep) }
            await second.act { pages.perform(.finish) }
            try await second.open(room)
            try await second.settle("Bob's message readable on the new Mac") {
                (try? second.shownMessages().contains { $0.event == before && $0.text == "Before the new Mac" }) == true
            }
            let published = try await scenario.server.publishedKeys(of: alice.userID, device: try second.device, as: alice)

            // Assert
            #expect(methods == [.verifyWithAnotherDevice, .verifyWithRecoveryKey])
            #expect(keyPage == "Enter your recovery key")
            #expect(published.deviceSignedBySelfSigning)
            #expect(firstRun.ended)
            #expect(window.firstRun == nil, "the window let first run go once it ended")
        }
    }

    /// Row A12: Alice's identity was published by another client's device (EI's driver, which signs that device), and
    /// she signs in on a new Mac. Verify This Mac's Use Another Device sends `m.key.verification.request` to that
    /// device, which its driver receives naming the Mac, and the Verify window opens on the request; it never sits
    /// waiting with nothing sent.
    @Test func useAnotherDeviceAsksTheDeviceAnotherClientSigned() async throws {
        try await SecurityPeers.run { scenario, peers in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let phone = try await peers.anotherDevice(of: alice)
            try await phone.publishIdentity()
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice, keepingFirstRun: true)
            let window = try app.window
            try await app.settle("Verify This Mac shown after the sign-in") { window.firstRun?.controller?.step == .verify }
            let pages = try #require(window.firstRun?.controller)
            let mac = try app.device

            // Act
            await app.act { pages.perform(.verifyWithAnotherDevice) }
            try await app.settle("the Verify window open on the request") { (try? app.verificationSheet)??.state.step == .waitingForPeer }
            let drained = try await phone.nio.peer.send("ext_ei_verify_drain")
            let requests = try drained.member("events").elements().filter { (try? $0.decode(String.self, at: "type")) == "m.key.verification.request" }

            // Assert
            #expect(requests.count == 1)
            #expect(try requests.first?.member("content").decode(String.self, at: "from_device") == mac.rawValue)
        }
    }

    /// Alice's identity was published by another client's device, which signs out while Verify This Mac shows, so no
    /// device can verify the new Mac any more. Use Another Device says so on the page at once ("None of your devices can verify this one"),
    /// in place of waiting out its deadline with nothing sent, and Use Recovery Key is still offered.
    @Test func useAnotherDeviceSaysWhenNoDeviceCanVerify() async throws {
        try await SecurityPeers.run { scenario, peers in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let phone = try await peers.anotherDevice(of: alice)
            try await phone.publishIdentity()
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice, keepingFirstRun: true)
            let window = try app.window
            try await app.settle("Verify This Mac shown after the sign-in") { window.firstRun?.controller?.step == .verify }
            let pages = try #require(window.firstRun?.controller)
            let logout = try await phone.nio.peer.send("raw_request", ["method": "POST", "path": "/_matrix/client/v3/logout", "body": [:]])
            try await app.settle("the phone's sign-out read by the app") {
                if case .thisDeviceUnverified(let options)? = try? app.ownIdentity() { options.verifiers.isEmpty } else { false }
            }

            // Act
            await app.act { pages.perform(.verifyWithAnotherDevice) }
            try await app.settle("Verify This Mac says why") { pages.stage == .page && Self.refusal(on: pages.page) != nil }

            // Assert
            #expect(try logout.decode(Int.self, at: "status") == 200)
            #expect(Self.refusal(on: pages.page) == "None of your devices can verify this one. Use your recovery key instead.")
            #expect(pages.page.parts.contains { if case .method(let method) = $0 { method.action == .verifyWithAnotherDevice } else { false } })
        }
    }

    /// The refusal a page says, if any.
    static func refusal(on page: SetupPage) -> String? {
        page.parts.lazy.compactMap { part -> String? in if case .notice(.refusal(let text)) = part { text } else { nil } }.first
    }

    /// F7: Alice's identity was published by another client's device, which signed out before this Mac signed in, and she
    /// has no recovery. This Mac does not hold the identity and nothing can verify it, so Set Up Recovery could only fail:
    /// first run leaves Keep Your Messages Safe out and goes straight to Get Notified.
    @Test func keepYourMessagesSafeIsLeftOutWhereThisMacCannotHoldTheIdentity() async throws {
        try await SecurityPeers.run { scenario, peers in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let phone = try await peers.anotherDevice(of: alice)
            _ = try await phone.publishIdentity()
            _ = try await phone.nio.peer.send("raw_request", ["method": "POST", "path": "/_matrix/client/v3/logout", "body": [:]])
            let app = try await scenario.launchApp()

            // Act
            _ = try await app.signIn(alice, keepingFirstRun: true)
            let window = try app.window
            try await app.settle("first run shown") { window.firstRun?.controller != nil }
            let pages = try #require(window.firstRun?.controller)
            let readiness = try app.securityOverview()?.recoveryReadiness

            // Assert
            #expect(readiness == .identityNotHeld)
            #expect(!pages.plan.steps.contains(.keepSafe), "\(pages.plan.steps)")
            #expect(pages.step == .notify)
        }
    }

    /// A new account's first run offers Keep Your Messages Safe, which makes nothing until Set Up Recovery; then it
    /// shows the recovery key it made, which opens the secret storage tuwunel holds; typing the key's last group and Continue moves on, Get Notified and Done follow, and no
    /// reminder is left. A Mac whose identity is new has nothing to verify, so Verify This Mac never shows.
    @Test func aNewAccountIsShownItsRecoveryKeyOnFirstRun() async throws {
        try await SecurityPeers.run { scenario, _ in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()

            // Act
            _ = try await app.signIn(alice, keepingFirstRun: true)
            let window = try app.window
            try await app.settle("Keep Your Messages Safe offered") { window.firstRun?.controller?.step == .keepSafe }
            let firstRun = try #require(window.firstRun)
            let offered = try #require(window.firstRun?.controller).page.footer.trailing?.action
            let untouched = try app.securityOverview()?.recovery
            await app.act { window.firstRun?.controller?.perform(.makeRecoveryKey) }
            try await app.settle("Keep Your Messages Safe with its key") {
                window.firstRun?.controller.map { pages in pages.step == .keepSafe && Self.key(on: pages.page) != nil } ?? false
            }
            let pages = try #require(window.firstRun?.controller)
            let steps = pages.plan.steps
            let key = try #require(Self.key(on: pages.page))
            let lastGroup = String(key.split(separator: " ").last ?? "")
            await app.act {
                pages.pageView.onEdit(.lastGroup, lastGroup)
                pages.perform(.keyWasSaved)
            }
            try await app.settle("the saved key confirmed and Keep Your Messages Safe left") { pages.step != .keepSafe }
            let next = pages.step
            let raw = try #require(RecoveryKeyBytes.base64(of: key))
            let verdict = try await SecretStorageChecker.with(alice, on: scenario.server) { checker in try await checker.check(key: raw) }
            await app.act { pages.perform(.skipStep) }
            await app.act { pages.perform(.skipStep) }
            await app.act { pages.perform(.finish) }
            try await app.settle("no reminder once recovery exists") { app.footBanner == nil }

            // Assert
            #expect(steps == [.keepSafe, .notify, .loginItems, .done], "\(steps)")
            #expect(offered == .makeRecoveryKey)
            #expect(untouched == .loaded(.notConfigured), "nothing is made before Set Up Recovery")
            #expect(next == .notify)
            #expect(verdict.consistent)
            #expect(firstRun.ended)
            #expect(window.firstRun == nil, "the window let first run go once it ended")
        }
    }

    /// The recovery key a Keep Your Messages Safe page shows.
    static func key(on page: SetupPage) -> String? {
        page.parts.lazy.compactMap { part -> String? in if case .recoveryKey(let key) = part, !key.isEmpty { key } else { nil } }.first
    }
}

extension CapabilityApp {
    /// The banner along the window's foot, while one shows.
    var footBanner: NotificationsBannerView? {
        (try? window)?.shell.footBanner as? NotificationsBannerView
    }
}
