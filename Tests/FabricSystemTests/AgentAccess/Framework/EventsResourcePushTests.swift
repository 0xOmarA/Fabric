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
/// both eras and across the account moving between the app and the agent; a read of the resource then gives those
/// events once each, in order; a conversation the grant hides and a client not yet approved are told nothing.
///
/// Each check waits, event-driven, for an update the connection is sent anyway (the subscribed conversation's or the
/// conversation list's) and reads what came before it: the hub names the events resource first in each event's changes
/// and one connection writes its notices in order, so a missing events update fails at once instead of waiting.
@Suite(.scratchDirectory, .serialized)
struct EventsResourcePushTests {
    /// Every trigger of `EventTrigger`, fired in turn with the update window run out between them: each is followed by
    /// an update of the events resource before the conversation list's update of the same event (bob's display name
    /// changes no conversation, so it is fenced by the message after it, and that segment holds two events updates); a
    /// read of the resource after the cursor taken before the first trigger gives each kind in that order, each event
    /// once; the connection is sent updates only for the URIs it subscribed to.
    @Test(arguments: [EventPushRun(owner: .app, era: .legacy), EventPushRun(owner: .agent, era: .modern)])
    func everyKindUpdatesTheEventsResourceAndItsReadGivesTheEventsInOrder(_ run: EventPushRun) async throws {
        try await MCPScenario.with(owner: run.owner) { kit in
            // Arrange
            let client = try await kit.client(.read, era: run.era)
            let uris = AccountURIs(account: kit.world.alice.user.userID)
            let start = try await kit.eventCursor(through: client)
            try await client.subscribe([uris.events, uris.conversations])
            let first = try await client.noticeMark()
            var segments: [EventTrigger: [String]] = [:]

            // Act
            for trigger in EventTrigger.allCases {
                let mark = try await client.noticeMark()
                try await kit.fire(trigger)
                if trigger == .displayNameChanged {
                    try await Self.runOutTheUpdateWindow(kit)
                    try await kit.fire(.message)
                }
                segments[trigger] = try await client.notices(from: mark, until: uris.conversations).uris
                try await Self.runOutTheUpdateWindow(kit)
            }
            let read = try await client.readResource(uris.events(after: start))
            let everything = try await client.serverLines(from: first).lines.compactMap { line -> String? in
                guard (try? line.decode(String.self, at: "method")) == "notifications/resources/updated" else {
                    return nil
                }
                return try? line.member("message").member("params").decode(String.self, at: "uri")
            }
            try await client.disconnect()
            await client.stop()

            // Assert
            for trigger in EventTrigger.allCases {
                let segment = segments[trigger] ?? []
                let expected = trigger == .displayNameChanged ? 2 : 1
                #expect(segment.count { $0 == uris.events } >= expected, "\(trigger): updates \(segment)")
                #expect(segment.first == uris.events, "\(trigger): updates \(segment)")
            }
            #expect(Set(everything).isSubset(of: [uris.events, uris.conversations]))
            let events = try Self.events(in: read)
            let kinds = events.compactMap { try? $0.decode(String.self, at: "kind") }
            #expect(Self.runs(of: kinds) == [
                "message", "mention", "invite", "new_direct_chat", "conversation_renamed", "display_name_changed", "message", "membership_changed",
            ])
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
            _ = try await bob.sendText(kit.rig.tenant.name("Hidden"), to: encrypted)
            try await kit.settle()
            try await Self.runOutTheUpdateWindow(kit)
            _ = try await bob.sendText(kit.rig.tenant.name("Shown"), to: kit.world.plainRoom)
            try await kit.settle()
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
            _ = try await bob.sendText(kit.rig.tenant.name("After approval"), to: kit.world.plainRoom)
            try await kit.settle()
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

    /// The account moves from the agent to the app and back while a modern client stays subscribed: bob's message
    /// under each owner updates the events resource, and a read after the cursor taken first gives the three messages
    /// once each, in the order bob sent them.
    @Test func theEventsResourceKeepsUpdatingAcrossTheAccountMovingBetweenAgentAndApp() async throws {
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
            var generation = try await kit.agent.waitForOwning(kit.world.alice.key)
            var app: ProcessRigHost?

            // Act
            for step in 0..<3 {
                if step == 1 {
                    let launched = try await kit.rig.launch(.app, arguments: HostSeededFault.arguments(kit.seeded, for: .app))
                    generation = try await launched.waitForOwning(kit.world.alice.key, after: generation)
                    app = launched
                    try await kit.settle()
                } else if step == 2, let launched = app {
                    try await launched.quit()
                    generation = try await kit.agent.waitForOwning(kit.world.alice.key, after: generation)
                    try await kit.settle()
                }
                try await Self.runOutTheUpdateWindow(kit)
                let mark = try await client.noticeMark()
                sent.append(try await bob.sendText(kit.rig.tenant.name("Owner \(step)"), to: kit.world.plainRoom))
                try await kit.settle()
                segments.append(try await client.notices(from: mark, until: plain).uris)
            }
            let read = try await client.readResource(uris.events(after: start))
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(segments == Array(repeating: [uris.events, plain], count: 3))
            let given = try Self.events(in: read).compactMap { try? $0.decode(EventId.self, at: "event_id") }
            #expect(given == sent)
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
