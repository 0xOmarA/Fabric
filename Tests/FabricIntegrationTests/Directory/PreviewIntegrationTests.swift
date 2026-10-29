import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import FabricTestTime
import Testing

/// Room summaries, peeks, guests and shared rooms against tuwunel (`room_summary.yaml`, `peeking_events.yaml`,
/// `room_initial_sync.yaml`, `mutual_rooms.yaml`, `guest_access.md`): Fabric's reader reads what a real server
/// serves to a user who is not in the room.
@Suite(.scratchDirectory)
struct PreviewIntegrationTests {
    /// A public room is summarised to someone outside it by ID and by alias, with its name, topic and member count
    /// (tuwunel leaves `join_rule` out for a public room, which the specification reads as public, so the summary
    /// has none and the pane offers a join), and the user's own membership follows their join; a room nobody knows
    /// is refused as forbidden, as tuwunel does not tell a missing room from a hidden one.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func roomSummaryBehavesAgainstTuwunel() async throws {
        try await DirectoryScenario.with(suite: "w122-summary") { scenario in
            // Arrange
            let room = try await scenario.createPublicRoom(name: "Summary Room", topic: "What the room is for", alias: "summary-room")
            let alias = try RoomAlias("#summary-room:\(scenario.instance.serverName)")
            let unknown = try RoomId("!nobody:\(scenario.instance.serverName)")

            // Act
            let byId = try await scenario.bobReader.summary(of: .room(room), via: [])
            let byAlias = try await scenario.bobReader.summary(of: .alias(alias), via: [])
            try await scenario.join(room, as: scenario.bob)
            let joined = try await scenario.bobReader.summary(of: .room(room), via: [])
            let missing = await DirectoryScenario.failure { () async throws(NetworkFailure) in _ = try await scenario.bobReader.summary(of: .room(unknown), via: []) }

            // Assert
            #expect(byId.id == room)
            #expect(byId.name == UserText("Summary Room"))
            #expect(byId.topic == UserText("What the room is for"))
            #expect(byId.joinedMembers == 1)
            #expect(byId.joinRule == nil)
            #expect(!byId.worldReadable)
            #expect(byId.membership != .joined)
            #expect(byAlias.id == room)
            #expect(byAlias.alias == alias)
            #expect(joined.membership == .joined)
            #expect(joined.joinedMembers == 2)
            #expect(missing == .rejected(.forbidden, status: 403))
        }
    }

    /// Someone outside a world-readable room reads its events and state through `initialSync` and then follows it
    /// through `/events` from the token the first read gave; the preview pane's model does the same by itself, so a
    /// message sent while the preview is shown appears below the peeked ones; a room that is not world-readable refuses
    /// with `M_FORBIDDEN` and shows nothing.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(1)))
    func peekingEventsBehavesAgainstTuwunel() async throws {
        try await DirectoryScenario.with(suite: "w122-peek") { scenario in
            // Arrange
            let open = try await scenario.createPublicRoom(name: "Open Air", worldReadable: true)
            let closed = try await scenario.createPublicRoom(name: "Closed Door")
            try await scenario.say("first", in: open, as: scenario.alice)
            try await scenario.say("second", in: open, as: scenario.alice)
            try await scenario.say("secret", in: closed, as: scenario.alice)

            // Act
            let peek = try await scenario.bobReader.peek(open)
            let token = try #require(peek.end)
            try await scenario.say("third", in: open, as: scenario.alice)
            let next = try await scenario.bobReader.peekNext(open, after: token, wait: .seconds(10))
            let followed = try await PreviewFollowing.bodies(of: open, through: scenario.bobReader, waitingFor: "fourth") {
                try await scenario.say("fourth", in: open, as: scenario.alice)
            }
            let refused = await DirectoryScenario.failure { () async throws(NetworkFailure) in _ = try await scenario.bobReader.peek(closed) }

            // Assert
            #expect(peek.events.compactMap(Self.body).contains("first"))
            #expect(peek.events.compactMap(Self.body).contains("second"))
            #expect(peek.state.map(Self.type).contains("m.room.name"))
            #expect(next.events.compactMap(Self.body) == ["third"])
            #expect(next.end != nil)
            #expect(followed.prefix(3) == ["first", "second", "third"])
            #expect(followed.last == "fourth")
            guard case .rejected(let kind, _)? = refused else {
                Issue.record("a closed room answered \(String(describing: refused))")
                return
            }
            #expect(kind == .forbidden)
        }
    }

    /// `initialSync` of a world-readable room, asked as someone outside it, answers the room's visibility, the user's
    /// absent membership, its newest events and its state, as the specification lists them.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func roomInitialSyncBehavesAgainstTuwunel() async throws {
        try await DirectoryScenario.with(suite: "w122-initial-sync") { scenario in
            // Arrange
            let room = try await scenario.createPublicRoom(name: "Initial", worldReadable: true)
            try await scenario.say("hello outsiders", in: room, as: scenario.alice)
            let sender = try AccountSender(instance: scenario.instance, account: scenario.bob)
            let key = try AccountKey("00112233445566778899aabbccddeeff")

            // Act
            let response = try await sender.read(RoomInitialSync(roomId: room), scope: .account(key), options: ReadOptions(base: SendOptions(trace: .random()))).value

            // Assert
            #expect(response.roomId == room)
            #expect(response.messages?.chunk.compactMap(Self.body).contains("hello outsiders") == true)
            #expect(response.state?.map(Self.type).contains("m.room.name") == true)
            #expect(response.membership != .join)
        }
    }

    /// Moderation policy rules written into a policy room read as tiles: each rule with its entity pattern,
    /// recommendation and reason, and a rule removed by empty content as a removal.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func moderationPoliciesBehaveAgainstTuwunel() async throws {
        try await DirectoryScenario.with(suite: "w122-policies") { scenario in
            // Arrange
            let room = try await scenario.createPublicRoom(name: "Policy list", worldReadable: true)
            func rule(_ type: String, _ key: String, _ content: JSONObject) async throws {
                _ = try await scenario.executor.expect(
                    SetRoomStateWithKey(roomId: room, eventType: try EventType(type), stateKey: StateKey(key), content: content), as: scenario.alice)
            }
            let ban = JSONObject(members: [
                JSONObject.Member(key: "entity", value: "@spam*:evil.example"), JSONObject.Member(key: "recommendation", value: "m.ban"),
                JSONObject.Member(key: "reason", value: "spam waves"),
            ])
            try await rule("m.policy.rule.user", "spammers", ban)
            try await rule("m.policy.rule.server", "evil", JSONObject(members: [JSONObject.Member(key: "entity", value: "evil.example"), JSONObject.Member(key: "recommendation", value: "m.ban")]))
            try await rule("m.policy.rule.room", "gone", JSONObject(members: [JSONObject.Member(key: "entity", value: "!old:evil.example"), JSONObject.Member(key: "recommendation", value: "m.ban")]))
            try await rule("m.policy.rule.room", "gone", JSONObject())

            // Act
            let peek = try await scenario.bobReader.peek(room)
            var outcomes: [String: ModerationPolicyOutcome] = [:]
            for received in peek.state {
                guard case .object(let event) = received.jsonValue(), case .string(let type)? = event["type"], type.hasPrefix("m.policy.rule."),
                    case .string(let key)? = event["state_key"], let content = event["content"]
                else {
                    continue
                }
                let target: PolicyRuleTarget =
                    switch type {
                    case "m.policy.rule.user": .user
                    case "m.policy.rule.server": .server
                    default: .room
                    }
                outcomes[key] = ModerationPolicyTile.of(target, content: try JSONDocument.parse(content.encoded()).root)
            }

            // Assert
            #expect(
                outcomes == [
                    "spammers": .rule(ModerationPolicyTile(target: .user, entity: UserText("@spam*:evil.example"), recommendation: .ban, reason: UserText("spam waves"))),
                    "evil": .rule(ModerationPolicyTile(target: .server, entity: UserText("evil.example"), recommendation: .ban, reason: nil)),
                    "gone": .removed,
                ])
        }
    }

    /// The rooms two users share are the rooms both are joined to, as the server lists them; a user the account
    /// shares nothing with has none.
    @Test(.reservedServerSlots(1))
    func mutualRoomsBehavesAgainstTuwunel() async throws {
        try await DirectoryScenario.with(suite: "w122-mutual") { scenario in
            // Arrange
            let shared = try await scenario.createPublicRoom(name: "Shared One")
            let alsoShared = try await scenario.createPublicRoom(name: "Shared Two")
            let aliceOnly = try await scenario.createPublicRoom(name: "Alice Only")
            try await scenario.join(shared, as: scenario.bob)
            try await scenario.join(alsoShared, as: scenario.bob)

            // Act
            let read = try await scenario.aliceReader.mutualRooms(with: scenario.bob.userID)
            let noneRead = try await scenario.aliceReader.mutualRooms(with: try UserId("@nobody:\(scenario.instance.serverName)"))
            guard case .page(let page) = read, case .page(let none) = noneRead else {
                Issue.record("tuwunel, which advertises v1.19, did not serve the list: \(read), \(noneRead)")
                return
            }
            let merged = MutualRooms.merged(local: [shared], server: page.rooms)

            // Assert
            #expect(Set(page.rooms) == [shared, alsoShared])
            #expect(!page.rooms.contains(aliceOnly))
            #expect(page.total == 2)
            #expect(page.next == nil)
            #expect(none.rooms.isEmpty)
            #expect(merged.first == MutualRoom(room: shared, source: .both))
            #expect(merged.last == MutualRoom(room: alsoShared, source: .server))
        }
    }
}

/// The preview pane's model over a real reader: it peeks, then follows the room through `/events` by itself.
@MainActor
enum PreviewFollowing {
    /// The message bodies the model shows for `room`, read through `reader`, once `send` (run after the peek is shown)
    /// made a message saying `expected` arrive, or once the following ended without it (what was shown then); the model
    /// is closed before returning and its tasks have ended. Every wait is on the model's own observation callbacks (its
    /// state and `runningTasks`), never on a clock, and a following that stops early ends the wait at once.
    static func bodies(
        of room: RoomId, through reader: DirectoryReader, waitingFor expected: String, after send: @Sendable () async throws -> Void
    ) async throws -> [String] {
        let model = RoomPreviewModel(source: DirectoryReaderPreviews(reader: reader), time: ManualTimeSource().timeSource)
        model.open(.room(room), via: [])
        _ = try await observedValue { peekedBodies(of: model) }
        try await send()
        let shown = try await observedValue { () -> [String]? in
            let bodies = peekedBodies(of: model)
            if bodies?.contains(expected) == true {
                return bodies
            }
            return model.runningTasks == 0 ? bodies ?? [] : nil
        }
        model.close()
        _ = try await observedValue { model.runningTasks == 0 ? true : nil }
        return shown
    }

    /// The message bodies of the peek `model` shows, or nil while it shows none.
    private static func peekedBodies(of model: RoomPreviewModel) -> [String]? {
        guard case .showing(let preview) = model.state, case .peeked(let peek) = preview.content else {
            return nil
        }
        return peek.events.compactMap(PreviewIntegrationTests.body)
    }
}

/// Reading what a peek returned.
extension PreviewIntegrationTests {
    /// The `body` of a message event, `nil` for any other event.
    static func body(_ received: ReceivedEvent) -> String? {
        guard case .object(let event) = received.jsonValue(), case .object(let content)? = event["content"], case .string(let body)? = content["body"] else {
            return nil
        }
        return body
    }

    /// The `type` of an event.
    static func type(_ received: ReceivedEvent) -> String {
        guard case .object(let event) = received.jsonValue(), case .string(let type)? = event["type"] else {
            return ""
        }
        return type
    }
}
