import FabricAppRole
import FabricCore
import FabricJSON
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The account's "Show when I'm online" setting follows the server once, however many surfaces ask for it (the rail's
/// own avatar and the profile menu from launch, Settings' account panes when they open), through the app as it ships
/// against tuwunel. The app's listener answers every presence read `offline` (as a server that has not seen the account
/// online yet), so no judgement of the server ends the reads early: a second follower would read the account's own
/// presence again when it starts and again once it sees the session's sync live.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct PresenceFollowCapabilityTests {
    /// Alice signs in and the account's one follower makes both of its own reads: one when it starts, and one once the
    /// session's sync is live (the server has then taken this session's `set_presence`). Opening Account Information
    /// then adds no read of her own presence, as the listener's record of every request shows.
    ///
    /// The order is forced, not left to the machine's speed: the listener holds the app's first `/sync` until the
    /// follower's first read is answered, then lets it go, and the count before Settings opens is taken only once the
    /// follower has judged the server after that sync (`serverPresence` is no longer `unknown`: kept, when the sync
    /// reported someone online, or switched off, when its read after the sync answered offline). Before 2026-11-17 the
    /// count was taken at the first rest after sign-in; on a busy Mac the first sync could land after it, so the
    /// follower's own read after the sync was counted against Settings (one more read, in two candidates of 2026-11-16).
    ///
    /// The reads are counted as the app asked for them (`PresenceReads.readsSent(of:)`: every follower's and every
    /// surface's read of the account's own presence goes through it), not as requests on the wire: on a busy Mac the
    /// listener saw one more request than the app asked for, after the follower's judgement, in two whole runs of
    /// 2026-11-17, where no follower read was left to make; a request the transport sends again by itself is one read of
    /// the app. The listener's count is kept in the message.
    @Test func openingSettingsStartsNoSecondPresenceFollower() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            _ = try await app.listener.addRule(
                ProxyMatch(method: .get, path: "^/_matrix/client/v3/presence/"),
                .replace(ReplacementResponse(status: 200, body: .json(["presence": "offline"])), forward: .never))
            let firstSync = try await app.listener.addRule(
                ProxyMatch(method: .get, path: "^/_matrix/client/v3/sync$", since: .absent), .hold(name: Self.firstSync, until: .release))
            let session = try await app.signIn(alice)
            let presence = session.settings.presence
            try await app.settle("the follower's first read, the first sync held", untilAsync: { (try? await Self.presenceReads(app.listener)) == 1 })
            let judgedBeforeSync = presence.serverPresence
            try await app.listener.removeRule(firstSync)
            let released = try await app.listener.release(name: Self.firstSync)
            try await app.settle("the follower's judgement after the first sync") { presence.serverPresence != .unknown }
            let reads = try await app.presenceReads()
            let before = await reads.readsSent(of: alice.userID)
            let wireBefore = try await Self.presenceReads(app.listener)

            // Act
            _ = try await app.openAccountInformation()
            try await app.settle("Account Information at rest") { true }
            let after = await reads.readsSent(of: alice.userID)
            let wireAfter = try await Self.presenceReads(app.listener)

            // Assert
            #expect(judgedBeforeSync == .unknown)
            #expect(released == 1)
            #expect(before == 2, "the follower asked \(before) reads before Settings opened, the wire saw \(wireBefore)")
            #expect(
                after == before,
                "opening Settings asked \(after - before) more reads of the account's own presence (the wire saw \(wireAfter - wireBefore) more; the server judged \(presence.serverPresence))")
        }
    }

    /// The name of the hold on the app's first `/sync`.
    static let firstSync = "first-sync"

    /// The presence reads the listener passed on so far.
    static func presenceReads(_ listener: FaultProxy) async throws -> Int {
        try await listener.log().filter { $0.method == "GET" && $0.path.hasPrefix("/_matrix/client/v3/presence/") }.count
    }
}
