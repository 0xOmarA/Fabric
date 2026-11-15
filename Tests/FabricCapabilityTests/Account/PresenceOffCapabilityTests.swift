import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Presence on a server that has it switched off, through the app as it ships (owner decision 15: a control the server
/// cannot honour is not shown; DESIGN 3.13.12, 3.24.1): tuwunel then refuses every presence request with `M_FORBIDDEN`,
/// Synapse accepts every update, drops it and reports everyone offline. On both, once the app has seen it, Account
/// Information's Online status holds one line in place of Show when I'm online and the Status field, the profile menu
/// offers neither Status… nor Show When I'm Online, and no one's presence is shown (never a guessed "Offline" or
/// "Away"). On a server that keeps presence everything is offered. The oracles are what each server answers Bob.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct PresenceOffCapabilityTests {
    /// The four servers: tuwunel and Synapse, each with presence kept and switched off.
    nonisolated static let servers: [(HomeserverKind, PresenceKeeping)] = [(.tuwunel, .switchedOff), (.synapse, .switchedOff), (.tuwunel, .kept), (.synapse, .kept)]

    /// Alice signs in and opens Account Information, Bob's members row and his person page; what the app offers and
    /// shows follows what the server does with presence.
    @Test(arguments: servers)
    func presenceControlsAndLinesFollowWhatTheServerKeeps(on kind: HomeserverKind, presence: PresenceKeeping) async throws {
        try await CapabilityScenario.run(configuration: ServerConfiguration(presence: presence), on: kind) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            let session = try await app.signIn(alice)
            try await app.open(room)
            let window = try app.window

            // Act
            let form = try await app.openAccountInformation()
            try await app.settle("what the server does with presence judged") { session.settings.presence.serverPresence != .unknown }
            let judged = session.settings.presence.serverPresence
            let facts = form.facts
            let menu = window.profileMenu().items.compactMap(\.action)
            await app.act { window.openConversationDetails(tab: .members) }
            try await app.settle("Bob in the members list") { PresenceCapabilityTests.member(bob.user, in: window) != nil }
            let row = PresenceCapabilityTests.member(bob.user, in: window)
            let page = try await app.openProfile(of: bob.user)
            let aliceAtTheServer = try? await scenario.server.presence(of: alice.userID, as: bob.account).presence
            let syncs = try await app.listener.log().filter { $0.path == "/_matrix/client/v3/sync" }.compactMap { $0.query["set_presence"] }

            // Assert
            let showOnline = NSSelectorFromString("toggleShowOnline:")
            let status = NSSelectorFromString("openStatusSettings:")
            #expect(syncs.contains("online"))
            switch presence {
            case .switchedOff:
                #expect(judged == .switchedOff(kind == .tuwunel ? .refused : .readBackOffline))
                #expect(facts.presenceOff)
                #expect(facts.showOnline == nil)
                #expect(facts.status == nil)
                #expect(!menu.contains(showOnline))
                #expect(!menu.contains(status))
                #expect(row?.presence == nil)
                #expect(row?.status == nil)
                #expect(page.presence == nil)
                #expect(aliceAtTheServer == (kind == .tuwunel ? nil : "offline"))
            case .kept:
                #expect(judged == .kept)
                #expect(!facts.presenceOff)
                #expect(facts.showOnline == true)
                #expect(menu.contains(showOnline))
                #expect(menu.contains(status))
                #expect(aliceAtTheServer == "online")
            }
        }
    }

    /// The server refuses presence while Alice signs in (the app's listener answers every presence request 403, as a
    /// tuwunel with presence off does): Online status holds its line. The refusal ends and Alice opens Settings again:
    /// Show when I'm online and the Status field are back.
    @Test func controlsComeBackWhenTheServerKeepsPresenceAgain() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            let refusal = try await app.listener.addRule(
                ProxyMatch(path: "^/_matrix/client/v3/presence/"),
                .replace(
                    ReplacementResponse(status: 403, body: .json(["errcode": "M_FORBIDDEN", "error": "Presence is disabled on this server"])),
                    forward: .never))
            let session = try await app.signIn(alice)
            let form = try await app.openAccountInformation()
            try await app.settle("Online status's line") { form.facts.presenceOff }
            let refused = form.facts

            // Act
            try await app.listener.removeRule(refusal)
            _ = try await app.openAccountInformation()
            try await app.settle("Show when I'm online back") { !form.facts.presenceOff && form.facts.showOnline != nil }

            // Assert
            #expect(refused.showOnline == nil)
            #expect(refused.status == nil)
            #expect(session.settings.presence.serverPresence == .kept)
            #expect(form.facts.showOnline == true)
            #expect(form.facts.status != nil)
        }
    }
}
