import FabricCore
import FabricJSON
import FabricRuntime
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The events resource's push route (agent access 8.6, 9) through the production composition, the shipped relay and
/// the official MCP Python SDK subscribing as a client does: a client subscribed to `fabric://account/{account}/events`
/// is sent `notifications/resources/updated` for it after every kind of event, whichever process owns the account, in
/// both eras and across the app quitting and the agent taking the account over; a read of the resource then gives those
/// events once each, in order; a conversation the grant hides and a client not yet approved are told nothing.
///
/// Each check waits, event-driven, for an update the connection is sent anyway (the subscribed conversation's or the
/// conversation list's) and reads what came before it: the hub names the events resource first in each event's changes
/// and one connection writes its notices in order, so a missing events update fails at once instead of waiting.
@Suite(.scratchDirectory, .serialized)
struct EventsResourcePushTests {
    /// Every trigger of `EventTrigger`, each on a connection of its own subscribed to the events resource and a fence
    /// room (so no earlier update's one-second window folds this one's): the trigger, then a second later bob's
    /// message in the fence room, whose room update closes the segment; each segment holds at least two updates of the
    /// events resource (the trigger's and the fence message's, or the trigger's twice when it made several arrivals and
    /// the fence's folded), and updates only of the URIs subscribed. A read of the resource after the cursor taken
    /// before the first trigger gives each kind in that order, each event once.
    @Test(arguments: [EventPushRun(owner: .app, era: .legacy), EventPushRun(owner: .agent, era: .modern)])
    func everyKindUpdatesTheEventsResourceAndItsReadGivesTheEventsInOrder(_ run: EventPushRun) async throws {
        try await MCPScenario.with(owner: run.owner) { kit in
            // Arrange
            let client = try await kit.client(.read, era: run.era)
            let uris = AccountURIs(account: kit.world.alice.user.userID)
            let fenceRoom = try kit.scratchRoom()
            let fence = uris.conversation(fenceRoom)
            let start = try await kit.eventCursor(through: client)
            let bob = try await kit.nio(.bob)
            var segments: [EventTrigger: [String]] = [:]

            // Act
            for (index, trigger) in EventTrigger.allCases.enumerated() {
                if index > 0 {
                    try await client.disconnect()
                    try await kit.connect(client, as: kit.lastApprovedIdentity, era: run.era, declaring: nil)
                }
                try await client.subscribe([uris.events, fence])
                let mark = try await client.noticeMark()
                try await kit.fire(trigger)
                try await Self.runOutTheUpdateWindow(kit)
                _ = try await kit.counterpart { try await bob.sendText(kit.rig.tenant.name("Fence \(index)"), to: fenceRoom) }
                segments[trigger] = try await client.notices(from: mark, until: fence).uris
            }
            let read = try await client.readResource(uris.events(after: start))
            try await client.disconnect()
            await client.stop()

            // Assert
            for trigger in EventTrigger.allCases {
                let segment = segments[trigger] ?? []
                #expect(segment.count { $0 == uris.events } >= 2, "\(trigger): updates \(segment)")
                #expect(Set(segment).isSubset(of: [uris.events, fence]), "\(trigger): updates \(segment)")
            }
            let events = try Self.events(in: read)
            let kinds = events.compactMap { try? $0.decode(String.self, at: "kind") }
            #expect(Self.runs(of: kinds) == Self.runs(of: EventTrigger.allCases.flatMap { [$0.kind, "message"] }))
            let identities = events.compactMap { event -> String? in
                guard let id = try? event.decode(String.self, at: "event_id") else {
                    return nil
                }
                return id + "/" + ((try? event.decode(String.self, at: "revision")) ?? "")
            }
            #expect(Set(identities).count == identities.count)
        }
    }

    /// A client whose grant leaves encrypted conversations out, subscribed to the events resource and the plain room:
    /// bob's message in the encrypted room is not announced, his message in the plain room is, once. A client not yet
    /// approved, subscribed to the same URIs, is sent no update until it is approved: its first update comes after the
    /// list changes its approval sends, and is the events resource's for bob's next message.
    @Test func onlyEventsTheGrantShowsUpdateTheEventsResource() async throws {
        try await MCPScenario.with(owner: .app, world: [.encryptedRoom]) { kit in
            // Arrange
            let uris = AccountURIs(account: kit.world.alice.user.userID)
            let plain = uris.conversation(kit.world.plainRoom)
            let approved = try await kit.client(.read, era: .legacy, encrypted: .excluded)
            try await approved.subscribe([uris.events, plain])
            let identity = "claude-test-later"
            let later = try await kit.connect(as: identity, era: .legacy)
            try await later.subscribe([uris.events, plain])
            let approvedMark = try await approved.noticeMark()
            let laterMark = try await later.noticeMark()
            let bob = try await kit.nio(.bob)
            let encrypted = try await kit.parts.room(.encryptedRoom)

            // Act
            _ = try await kit.counterpart { try await bob.sendText(kit.rig.tenant.name("Hidden"), to: encrypted) }
            try await Self.runOutTheUpdateWindow(kit)
            _ = try await kit.counterpart { try await bob.sendText(kit.rig.tenant.name("Shown"), to: kit.world.plainRoom) }
            let seen = try await approved.notices(from: approvedMark, until: plain).uris
            let refused = try await later.callTool("get_operation", arguments: ["operation": "op_AAAAAAAAAAAAAAAAAAAAAA"])
            try await kit.settle()
            let options: JSONObject = [
                "encrypted": .string(EncryptedConversations.included.rawValue), "newPeople": .string(AskFirst.dontAsk.rawValue),
                "joining": .string(AskFirst.dontAsk.rawValue),
            ]
            _ = try await #require(kit.runningApp).command(
                "approveAgentClient", ["client": .string(identity), "scope": .string(GrantScope.read.rawValue), "options": .object(options)])
            try await kit.settle()
            try await Self.runOutTheUpdateWindow(kit)
            _ = try await kit.counterpart { try await bob.sendText(kit.rig.tenant.name("After approval"), to: kit.world.plainRoom) }
            let laterSeen = try await later.notices(from: laterMark, until: plain)
            let laterLines = try await later.serverLines(from: laterMark).lines
            for client in [approved, later] {
                try await client.disconnect()
                await client.stop()
            }

            // Assert
            #expect(seen == [uris.events, plain])
            #expect(try refused.decode(Bool.self, at: "is_error"))
            #expect(laterSeen.uris == [uris.events, plain])
            let methods = laterLines.compactMap { try? $0.decode(String.self, at: "method") }
            let approval = try #require(methods.firstIndex(of: "notifications/tools/list_changed"))
            let update = try #require(methods.firstIndex(of: "notifications/resources/updated"))
            #expect(approval < update)
        }
    }

    /// The account moves from the app to the agent while a modern client stays subscribed (the person quits the app):
    /// the scenario starts with the agent signing alice in and the app then taking her account over, so bob's first
    /// message is the app's, his second the agent's. Each updates the events resource, and a read after the cursor taken
    /// first gives the two messages once each, in the order bob sent them.
    @Test func theEventsResourceKeepsUpdatingWhenTheAppQuitsAndTheAgentTakesTheAccountOver() async throws {
        try await MCPScenario.with(start: .agentSignedInThenApp) { kit in
            // Arrange
            let uris = AccountURIs(account: kit.world.alice.user.userID)
            let plain = uris.conversation(kit.world.plainRoom)
            let client = try await kit.client(.read, era: .modern)
            let start = try await kit.eventCursor(through: client)
            try await client.subscribe([uris.events, plain])
            let bob = try await kit.nio(.bob)
            var sent: [EventId] = []
            var segments: [[String]] = []

            // Act
            for step in 0..<2 {
                if step == 1 {
                    try await kit.quitApp()
                }
                try await Self.runOutTheUpdateWindow(kit)
                let mark = try await client.noticeMark()
                sent.append(try await kit.counterpart { try await bob.sendText(kit.rig.tenant.name("Owner \(step)"), to: kit.world.plainRoom) })
                segments.append(try await client.notices(from: mark, until: plain).uris)
            }
            let read = try await client.readResource(uris.events(after: start))
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(segments == Array(repeating: [uris.events, plain], count: 2))
            let given = try Self.events(in: read).compactMap { try? $0.decode(EventId.self, at: "event_id") }
            #expect(given == sent)
        }
    }

    /// The account moves from the agent to the app while a modern client stays subscribed (the person opens the app
    /// while an agent app works): the agent owns alice's account, and the app then takes it over
    /// (`MCPScenario.takeOverWithApp()`), so bob's first message is the agent's as owner, his second the app's, which
    /// the agent host serving the client observes. Each updates the events resource, and a read after the cursor taken
    /// first gives the two messages once each, in the order bob sent them.
    @Test func theEventsResourceKeepsUpdatingWhenTheAppTakesTheAccountOverFromTheAgent() async throws {
        try await MCPScenario.with(owner: .agent) { kit in
            // Arrange
            let uris = AccountURIs(account: kit.world.alice.user.userID)
            let plain = uris.conversation(kit.world.plainRoom)
            let client = try await kit.client(.read, era: .modern)
            let start = try await kit.eventCursor(through: client)
            try await client.subscribe([uris.events, plain])
            let bob = try await kit.nio(.bob)
            var sent: [EventId] = []
            var segments: [[String]] = []

            // Act
            for step in 0..<2 {
                if step == 1 {
                    try await kit.takeOverWithApp()
                }
                try await Self.runOutTheUpdateWindow(kit)
                let mark = try await client.noticeMark()
                sent.append(try await kit.counterpart { try await bob.sendText(kit.rig.tenant.name("Owner \(step)"), to: kit.world.plainRoom) })
                segments.append(try await client.notices(from: mark, until: plain).uris)
            }
            let appOwns = try #require(kit.runningApp).ownership(of: kit.world.alice.key).last?.state == "owning"
            let read = try await client.readResource(uris.events(after: start))
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(appOwns)
            #expect(segments == Array(repeating: [uris.events, plain], count: 2))
            let given = try Self.events(in: read).compactMap { try? $0.decode(EventId.self, at: "event_id") }
            #expect(given == sent)
        }
    }

    /// A client may spell a URI otherwise than Fabric's canonical form (9): the events resource with the account's `@`
    /// and `:` left unencoded, the plain room's conversation with lower-case hex. Subscribed so in each era, alongside
    /// the canonical conversation list, it is told of bob's message by the canonical URIs, the events resource first
    /// and the conversation before the list, as a client that spelt them canonically is.
    @Test(arguments: [MCPClientEra.legacy, .modern])
    func aSubscriptionSpeltOtherwiseIsToldInCanonicalForm(_ era: MCPClientEra) async throws {
        try await MCPScenario.with(owner: .agent) { kit in
            // Arrange
            let alice = kit.world.alice.user.userID
            let uris = AccountURIs(account: alice)
            let plain = uris.conversation(kit.world.plainRoom)
            let client = try await kit.client(.read, era: era)
            let spelt = ["fabric://account/\(alice.rawValue)/events", plain.replacingOccurrences(of: "%3A", with: "%3a"), uris.conversations]
            try await client.subscribe(spelt)
            let mark = try await client.noticeMark()
            let bob = try await kit.nio(.bob)

            // Act
            _ = try await kit.counterpart { try await bob.sendText(kit.rig.tenant.name("Spelt"), to: kit.world.plainRoom) }
            let seen = try await client.notices(from: mark, until: uris.conversations).uris
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(spelt[0] != uris.events && spelt[1] != plain)
            #expect(seen == [uris.events, plain, uris.conversations])
        }
    }

    /// Moves every clock past the one-second window in which a URI's updates fold into one (8.4), so the next event's
    /// updates go at once.
    private static func runOutTheUpdateWindow(_ kit: MCPScenario) async throws {
        try await kit.rig.advance(by: .seconds(1))
        try await kit.settle()
    }

    /// The events of a read of the events resource.
    private static func events(in read: JSONView) throws -> [JSONView] {
        let text = try read.member("contents").elements().first.map { try $0.decode(String.self, at: "text") } ?? "{}"
        return try JSONDocument.parse(Array(text.utf8)).root.member("events").elements()
    }

    /// `kinds` with each run of one kind written once: a trigger may make several events of its kind (carol's
    /// invitation, join and leave), and the order of kinds is what the read must keep.
    private static func runs(of kinds: [String]) -> [String] {
        kinds.reduce(into: []) { runs, kind in
            if runs.last != kind {
                runs.append(kind)
            }
        }
    }
}

/// One owner and era the events resource's updates are checked under.
struct EventPushRun: Sendable, CustomTestStringConvertible {
    /// Who owns alice's account.
    let owner: MCPOwner
    /// The era the client speaks.
    let era: MCPClientEra

    /// The run in a test's report.
    var testDescription: String {
        "\(owner), \(era.rawValue)"
    }
}

/// The canonical URIs of one account's resources (agent access 9): every parameter percent-encoded as RFC 6570
/// simple expansion encodes it, which is what Fabric lists and sends.
struct AccountURIs: Sendable {
    /// The account's user ID, encoded.
    let account: String

    /// The URIs of `account`.
    init(account: UserId) {
        self.account = Self.encoded(account.rawValue)
    }

    /// `fabric://account/{account}/events`.
    var events: String {
        "fabric://account/\(account)/events"
    }

    /// `fabric://account/{account}/conversations`.
    var conversations: String {
        "fabric://account/\(account)/conversations"
    }

    /// The events after `cursor`.
    func events(after cursor: String) -> String {
        events + "?after=" + Self.encoded(cursor)
    }

    /// `fabric://account/{account}/conversation/{room}`.
    func conversation(_ room: RoomId) -> String {
        "fabric://account/\(account)/conversation/\(Self.encoded(room.rawValue))"
    }

    /// `text` with every character outside RFC 3986's unreserved set percent-encoded.
    private static func encoded(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~"))
            ?? text
    }
}
