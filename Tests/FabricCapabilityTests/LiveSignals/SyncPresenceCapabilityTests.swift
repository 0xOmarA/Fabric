import FabricAppRole
import FabricCore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// What Alice looks like to Bob while her Mac runs the window, the background agent, or both in turn (`presence.md`;
/// `sync.yaml` `set_presence`: "if the parameter is set to "offline" then the client is not marked as being online when
/// it uses this API"; "Idle timeout"; DC 6.3 step 2; PN 1.3.6): the window's `/sync` says `online` while Alice is at the
/// Mac, `unavailable` once she has been idle for five minutes, and `offline` once she switched Show when I'm online off;
/// the agent's `/sync` always says `offline`, so the agent running in the background never makes her look online. The oracles are outside the app: every `/sync` the app's listener
/// passed on, with its `set_presence`, and the presence tuwunel serves Bob and nio's sync applies.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SyncPresenceCapabilityTests {
    /// Window open: its syncs say `online` and Bob sees Alice online. Window quit with the agent running: every sync
    /// after the quit is the agent's and says `offline`, and Bob sees her offline.
    @Test func agentAloneNeverShowsThePersonOnline() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let (app, agent) = try await scenario.launchAppWithAgent()
            _ = try await app.signIn(alice)
            try await app.settle("the app at rest") { true }
            let server = scenario.server
            let windowSyncs = try await Self.presences(of: app.listener, since: 0)
            let withTheWindow = try await server.presence(of: alice.userID, as: bob.account).presence

            // Act
            try await app.quit()
            let quitMark = try await app.listener.logMark()
            let alone = try await agent.alone(after: app)
            _ = try await bob.sendText("Are you around?", to: room)
            try await alone.settle("the agent synced Bob's message") { (try? alone.posted().isEmpty) == false }
            let agentSyncs = try await Self.presences(of: app.listener, since: quitMark)
            let withTheAgent = try await server.presence(of: alice.userID, as: bob.account).presence
            let atNioWithTheAgent = try await bob.signals(in: room).presence[alice.userID]

            // Assert
            #expect(windowSyncs.contains("online"))
            #expect(!windowSyncs.contains(Self.absent))
            #expect(withTheWindow == "online")
            #expect(!agentSyncs.isEmpty)
            #expect(Set(agentSyncs) == ["offline"], "the agent's syncs carried set_presence \(agentSyncs)")
            #expect(withTheAgent == "offline")
            #expect(atNioWithTheAgent == "offline")
        }
    }

    /// The window open and Alice at the Mac: its syncs say `online` and Bob sees her online. No input for five minutes:
    /// the next sync says `unavailable` and Bob sees her away. Input again: the next sync says `online` and Bob sees her
    /// online. Each change rides on the sync after it, which Bob's message ends the long poll for.
    @Test func windowSaysUnavailableWhileThePersonIsIdle() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.settle("the app at rest") { true }
            let server = scenario.server
            let atTheMac = try await server.presence(of: alice.userID, as: bob.account).presence
            let atTheMacSyncs = try await Self.presences(of: app.listener, since: 0)

            // Act
            let idleMark = try await app.listener.logMark()
            app.input.lastInput(.seconds(301))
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

            // Assert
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
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let (app, agent) = try await scenario.launchAppWithAgent()
            _ = try await app.signIn(alice)
            try await app.settle("the app at rest") { true }
            let server = scenario.server

            // Act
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

            // Assert
            #expect(wasChecked)
            #expect(windowSyncs.last == "offline", "the window's syncs after the choice carried set_presence \(windowSyncs)")
            #expect(!windowSyncs.contains(Self.absent))
            #expect(!agentSyncs.isEmpty)
            #expect(Set(agentSyncs) == ["offline"], "the agent's syncs carried set_presence \(agentSyncs)")
            #expect(withTheAgent == "offline")
            #expect(atNio == "offline")
        }
    }

    /// What a `/sync` without `set_presence` is listed as: the server then marks the user online.
    static let absent = "(absent)"

    /// The `set_presence` of every `/sync` `listener` passed on from its log index `mark`, in order; `absent` for one
    /// without it.
    static func presences(of listener: FaultProxy, since mark: Int) async throws -> [String] {
        try await listener.log(since: mark).filter { $0.path == "/_matrix/client/v3/sync" }.map { $0.query["set_presence"] ?? absent }
    }
}
