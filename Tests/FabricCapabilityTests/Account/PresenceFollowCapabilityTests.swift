import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Testing

/// The account starts one presence follower for the rail, profile menu and Settings. Opening Settings on that account
/// also makes a one-shot read so the controls follow a server that has enabled or disabled presence since sign-in.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct PresenceFollowCapabilityTests {
    /// The listener answers the startup probes offline and holds the first sync until the first probe has returned; the
    /// first probe goes out once this process holds the account's lease, whenever that comes (N28L-34: a probe asked
    /// before the lease read nothing and was not asked again until the held sync, and the test waited for nothing on the
    /// wire), and a probe that never answers says how many presence reads were sent.
    /// It strips presence from sync so the probes alone determine what the follower shows. Build the account pane
    /// models before opening on the account so the recheck runs regardless of SwiftUI's first draw. Give that
    /// recheck a server that answers online, then close Settings and check that the original follower remains.
    /// The offscreen window is never ordered in, so deliver its close notification to the controller directly.
    @Test func openingSettingsStartsNoSecondPresenceFollower() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            let presenceRequest = ProxyMatch(method: .get, path: "^/_matrix/client/v3/presence/")
            let initialStatus = "Presence before opening Settings"
            let offline = try await app.listener.addRule(
                presenceRequest,
                .replace(ReplacementResponse(status: 200, body: .json(["presence": "offline", "status_msg": .string(initialStatus)])), forward: .never))
            _ = try await app.listener.addRule(
                .exactPath("/_matrix/client/v3/sync", method: .get), .rewrite([.delete(path: "presence")]))
            let firstSync = try await app.listener.addRule(
                ProxyMatch(method: .get, path: "^/_matrix/client/v3/sync$", since: .absent), .hold(name: Self.firstSync, until: .release))
            let session = try await app.signIn(alice)
            let presence = session.settings.presence
            let reads = try await app.presenceReads()
            do {
                try await app.settle("the first presence probe has returned, with sync held") { presence.statusMessage == initialStatus }
            } catch {
                Issue.record("no first probe answer: \(await reads.readsSent(of: alice.userID)) presence reads sent, follower starts \(presence.statistics.followerStarts)")
                throw error
            }
            #expect(presence.serverPresence == .unknown)
            try await app.listener.removeRule(firstSync)
            let released = try await app.listener.release(name: Self.firstSync)
            #expect(released == 1)
            try await app.settle("the follower judges presence switched off after sync") {
                presence.serverPresence == .switchedOff(.readBackOffline)
            }
            let startupReads = await reads.readsSent(of: alice.userID)
            let followerTasks = presence.runningTasks
            #expect(presence.statistics.followerStarts == 1)
            #expect(followerTasks == 2, "the store and server-report subscriptions")

            let window = try app.window
            await app.act { window.openSettings(.appearance) }
            let settings = try #require(window.settings)
            await app.act {
                _ = settings.panes.paneState(of: session.surface.key)
                settings.windowWillClose(.init(name: NSWindow.willCloseNotification, object: settings.window))
            }
            try #require(settings.panes.accountModels(session.surface.key) != nil)
            #expect(presence.statistics.settingsRechecks == 0)
            try await app.listener.removeRule(offline)
            _ = try await app.listener.addRule(
                presenceRequest, .replace(ReplacementResponse(status: 200, body: .json(["presence": "online"])), forward: .never))
            try await scenario.server.timeline.advance(by: .milliseconds(1))

            // Act
            let form = try await app.openAccountInformation()
            try await app.settle("the Settings recheck restores the presence controls") {
                presence.serverPresence == .kept && form.facts.showOnline == true
            }
            #expect(presence.statistics.followerStarts == 1)
            #expect(presence.statistics.settingsRechecks == 1)
            let readsWithSettings = await reads.readsSent(of: alice.userID)
            print("Presence probes: \(startupReads) before Settings, \(readsWithSettings) after; Settings rechecks: \(presence.statistics.settingsRechecks)")
            await app.act {
                settings.windowWillClose(.init(name: NSWindow.willCloseNotification, object: settings.window))
            }
            try await app.settle("after the Settings close notification") { true }

            // Assert
            #expect(settings.model.presence == .closed)
            #expect(session.settings.presence === presence)
            #expect(presence.statistics.followerStarts == 1)
            #expect(presence.runningTasks == followerTasks)
        }
    }

    /// The name of the hold on the app's first `/sync`.
    static let firstSync = "first-sync"
}
