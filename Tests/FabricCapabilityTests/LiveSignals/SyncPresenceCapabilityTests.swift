import FabricAppRole
import FabricCore
import FabricJSON
import FabricRuntime
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// What Alice looks like to Bob while her Mac runs the window, the background agent, or both in turn (`presence.md`;
/// `sync.yaml` `set_presence`: "if the parameter is set to "offline" then the client is not marked as being online when
/// it uses this API"; "Idle timeout"; DC 6.3 step 2; PN 1.3.6): the window's `/sync` says `online` while Alice is at the
/// Mac, `unavailable` once she has been idle for ten minutes or her screen locked, and `offline` once she switched Show
/// when I'm online off; the agent's `/sync` says `unavailable` (or `offline` while she is hidden), so the agent running
/// in the background never makes her look online. A change of whether she is at the Mac is sent once at the change
/// (`PUT /presence`), and only to a server that keeps presence. The oracles are outside the app: every `/sync` the app's listener
/// passed on, with its `set_presence`, and the presence tuwunel serves Bob and nio's sync applies.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SyncPresenceCapabilityTests {
    /// Window open: its syncs say `online` and Bob sees Alice online. Window quit with the agent running: every sync
    /// after the quit is the agent's and says `unavailable`, and Bob sees her away, never online.
    @Test func agentAloneNeverShowsThePersonOnline() async throws {
        try await CapabilityScenario.run { scenario in
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let (app, agent) = try await scenario.launchAppWithAgent()
            _ = try await app.signIn(alice)
            try await app.settle("the app at rest") { true }
            let server = scenario.server
            let windowSyncs = try await Self.presences(of: app.listener, since: 0)
            let withTheWindow = try await server.presence(of: alice.userID, as: bob.account).presence

            try await app.quit()
            let quitMark = try await app.listener.logMark()
            let alone = try await agent.alone(after: app)
            _ = try await bob.sendText("Are you around?", to: room)
            try await alone.settle("the agent synced Bob's message") { (try? alone.posted().isEmpty) == false }
            let agentSyncs = try await Self.presences(of: app.listener, since: quitMark)
            let withTheAgent = try await server.presence(of: alice.userID, as: bob.account).presence
            let atNioWithTheAgent = try await bob.signals(in: room).presence[alice.userID]

            #expect(windowSyncs.contains("online"))
            #expect(!windowSyncs.contains(Self.absent))
            #expect(withTheWindow == "online")
            #expect(!agentSyncs.isEmpty)
            #expect(Set(agentSyncs) == ["unavailable"], "the agent's syncs carried set_presence \(agentSyncs)")
            #expect(withTheAgent == "unavailable")
            #expect(atNioWithTheAgent == "unavailable")
        }
    }

    /// The window open and Alice at the Mac: its syncs say `online` and Bob sees her online. No input for ten minutes:
    /// the next sync says `unavailable` and Bob sees her away. Input again: the next sync says `online` and Bob sees her
    /// online. Each change rides on the sync after it, which Bob's message ends the long poll for.
    @Test func windowSaysUnavailableWhileThePersonIsIdle() async throws {
        try await CapabilityScenario.run { scenario in
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.settle("the app at rest") { true }
            let server = scenario.server
            let atTheMac = try await server.presence(of: alice.userID, as: bob.account).presence
            let atTheMacSyncs = try await Self.presences(of: app.listener, since: 0)

            let idleMark = try await app.listener.logMark()
            app.input.lastInput(.seconds(601))
            _ = try await bob.sendText("Are you around?", to: room)
            try await app.settle("Alice away at tuwunel", untilAsync: {
                (try? await server.presence(of: alice.userID, as: bob.account))?.presence == "unavailable"
            })
            let idleSyncs = try await Self.presences(of: app.listener, since: idleMark)
            let atNioIdle = try await bob.signals(in: room).presence[alice.userID]
            let backMark = try await app.listener.logMark()
            app.input.lastInput(.seconds(2))
            _ = try await bob.sendText("There you are", to: room)
            try await app.settle("Alice online again at tuwunel", untilAsync: {
                (try? await server.presence(of: alice.userID, as: bob.account))?.presence == "online"
            })
            let backSyncs = try await Self.presences(of: app.listener, since: backMark)

            #expect(atTheMac == "online")
            #expect(Set(atTheMacSyncs) == ["online"], "the window's syncs at the Mac carried set_presence \(atTheMacSyncs)")
            #expect(idleSyncs.contains("unavailable"), "the window's syncs once idle carried set_presence \(idleSyncs)")
            #expect(!idleSyncs.dropFirst().contains("online"), "an idle window's syncs after the first carried set_presence \(idleSyncs)")
            #expect(atNioIdle == "unavailable")
            #expect(backSyncs.last == "online", "the window's syncs back at the Mac carried set_presence \(backSyncs)")
        }
    }

    /// Alice switches Show when I'm online off with the window open: the window's later syncs say `offline` and Bob
    /// sees her offline. She quits the window: the agent's syncs say `offline` too, and she stays offline to Bob.
    @Test func presenceSwitchedOffStaysOffThroughTheAgent() async throws {
        try await CapabilityScenario.run { scenario in
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let (app, agent) = try await scenario.launchAppWithAgent()
            _ = try await app.signIn(alice)
            try await app.settle("the app at rest") { true }
            let server = scenario.server

            let offMark = try await app.listener.logMark()
            let wasChecked = try await app.chooseShowOnline()
            try await app.settle("Alice offline at tuwunel", untilAsync: {
                (try? await server.presence(of: alice.userID, as: bob.account))?.presence == "offline"
            })
            try await app.settle("a window sync after the choice", untilAsync: {
                (try? await Self.presences(of: app.listener, since: offMark))?.last == "offline"
            })
            let windowSyncs = try await Self.presences(of: app.listener, since: offMark)
            try await app.quit()
            let quitMark = try await app.listener.logMark()
            let alone = try await agent.alone(after: app)
            _ = try await bob.sendText("Are you around?", to: room)
            try await alone.settle("the agent synced Bob's message") { (try? alone.posted().isEmpty) == false }
            let agentSyncs = try await Self.presences(of: app.listener, since: quitMark)
            let withTheAgent = try await server.presence(of: alice.userID, as: bob.account).presence
            let atNio = try await bob.signals(in: room).presence[alice.userID]

            #expect(wasChecked)
            #expect(windowSyncs.last == "offline", "the window's syncs after the choice carried set_presence \(windowSyncs)")
            #expect(!windowSyncs.contains(Self.absent))
            #expect(!agentSyncs.isEmpty)
            #expect(Set(agentSyncs) == ["offline"], "the agent's syncs carried set_presence \(agentSyncs)")
            #expect(withTheAgent == "offline")
            #expect(atNio == "offline")
        }
    }

    /// Alice's screen locks with the window open: the app tells the server at once, with one `PUT /presence` (the
    /// server then serves her `unavailable`), and Carol, a third member syncing on her own, sees Alice away; while it stays locked the window's
    /// syncs say `unavailable` and no other presence request goes out. The unlock sends one `online`, and Carol sees
    /// Alice online again. On tuwunel and on Synapse.
    @Test(arguments: HomeserverKind.allCases)
    func lockSendsAwayOnceAndCarolSeesIt(on kind: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: kind) { scenario in
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let carol = try await scenario.server.registerUser(prefix: "carol")
            let room = try await bob.createRoom(named: "Plans", members: [alice, carol])
            let app = try await scenario.launchApp(sessionEvents: .posted)
            let events = try #require(app.events)
            _ = try await app.signIn(alice)
            let server = scenario.server
            try await app.settle("Alice online", untilAsync: { (try? await server.presence(of: alice.userID, as: bob.account))?.presence == "online" })
            var watch = try await PresenceWatch.start(carol, on: server)

            // Synapse can already show Alice online without sending her a presence
            // report. Establish support in her app before expecting a one-off PUT.
            try await bob.setPresence("unavailable")
            try await app.settle("Alice sees Bob away", untilAsync: {
                try app.ephemeral().presence[bob.user]?.state == "unavailable"
            })
            let lockMark = try await app.listener.logMark()
            events.post(.sessionInactive)
            try await app.settle("Alice away at the server", untilAsync: {
                (try? await server.presence(of: alice.userID, as: bob.account))?.presence == "unavailable"
            })
            _ = try await bob.sendText("Are you around?", to: room)
            try await app.settle("a locked window's sync", untilAsync: {
                (try? await Self.presences(of: app.listener, since: lockMark))?.contains("unavailable") ?? false
            })
            _ = try await bob.sendText("Still there?", to: room)
            try await app.settle("another locked window's sync", untilAsync: {
                ((try? await Self.presences(of: app.listener, since: lockMark))?.filter { $0 == "unavailable" }.count ?? 0) >= 2
            })
            let lockedPuts = try await Self.presencePuts(of: app.listener, since: lockMark)
            let lockedSyncs = try await Self.presences(of: app.listener, since: lockMark)
            let carolLocked = try await watch.next(of: alice.userID)
            try await app.settle("Alice's syncs while locked") { true }
            let unlockMark = try await app.listener.logMark()
            app.input.lastInput(.seconds(1))
            events.post(.sessionActive)
            try await app.settle("Alice online again at the server", untilAsync: {
                (try? await server.presence(of: alice.userID, as: bob.account))?.presence == "online"
            })
            let backPuts = try await Self.presencePuts(of: app.listener, since: unlockMark)
            let carolBack = try await watch.next(of: alice.userID)

            #expect(lockedPuts.count == 1, "presence requests while locked: \(lockedPuts)")
            #expect(!lockedSyncs.dropFirst().contains("online"), "a locked window's syncs carried set_presence \(lockedSyncs)")
            #expect(carolLocked.contains("unavailable"), "Carol saw Alice as \(carolLocked) while locked")
            #expect(!carolLocked.contains("online"), "Carol saw Alice as \(carolLocked) while locked")
            #expect(backPuts.count == 1, "presence requests after the unlock: \(backPuts)")
            #expect(carolBack.last == "online", "Carol saw Alice as \(carolBack) after the unlock")
        }
    }

    /// What a `/sync` without `set_presence` is listed as: the server then marks the user online.
    static let absent = "(absent)"

    /// The `set_presence` of every `/sync` `listener` passed on from its log index `mark`, in order; `absent` for one
    /// without it.
    static func presences(of listener: FaultProxy, since mark: Int) async throws -> [String] {
        try await listener.log(since: mark).filter { $0.path == "/_matrix/client/v3/sync" }.map { $0.query["set_presence"] ?? absent }
    }

    /// The paths of every `PUT /presence/{userId}/status` `listener` passed on from its log index `mark`, in order.
    static func presencePuts(of listener: FaultProxy, since mark: Int) async throws -> [String] {
        try await listener.log(since: mark).filter { $0.method == "PUT" && $0.path.contains("/presence/") && $0.path.hasSuffix("/status") }.map(\.path)
    }
}

/// What one member's own `/sync` receives of others' presence, as a client of another person does: it syncs with
/// `set_presence=offline`, so its syncing changes nobody's presence, and answers the `m.presence` events that arrived
/// since its last read.
struct PresenceWatch {
    /// The member who watches.
    let account: TestAccount
    let server: CapabilityServer
    /// The position after the last read.
    var since: String

    /// A watch of `account` on `server` from now on.
    static func start(_ account: TestAccount, on server: CapabilityServer) async throws -> PresenceWatch {
        let first = try await sync(account, on: server, since: nil)
        return PresenceWatch(account: account, server: server, since: try first.root.decode(String.self, at: "next_batch"))
    }

    /// The presence states of `user` that arrived since the last read, in order.
    mutating func next(of user: UserId) async throws -> [String] {
        let answer = try await Self.sync(account, on: server, since: since)
        since = try answer.root.decode(String.self, at: "next_batch")
        guard let events = try? answer.root.member("presence").member("events").elements() else {
            return []
        }
        return events.compactMap { event in
            guard (try? event.decode(String.self, at: "sender")) == user.rawValue else {
                return nil
            }
            return try? event.member("content").decode(String.self, at: "presence")
        }
    }

    /// One `/sync` of `account` that waits for nothing.
    private static func sync(_ account: TestAccount, on server: CapabilityServer, since: String?) async throws -> JSONDocument {
        var query = ["timeout": "0", "set_presence": "offline", "filter": #"{"room":{"timeline":{"limit":1}}}"#]
        query["since"] = since
        let path = "/_matrix/client/v3/sync"
        return try await server.tenant.request(RawAdminRequest(method: .get, path: path, query: query), as: account).requiring(status: 200..<300, path: path)
            .document()
    }
}
