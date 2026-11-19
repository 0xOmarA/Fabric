@testable import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricRuntime
import FabricSync
import FabricTestScratchTesting
import Testing

/// The read tools' parts that need no server (agent access 15, 8.3, 5.6): the kinds `wait_for_events` lists are the
/// catalog's, room names read as the sidebar writes them, a member event's change is told apart for the closed
/// discriminators, the catalog's gates name what an account or a conversation does not offer, and a wait narrows to its
/// conversations, senders and count.
@Suite(.scratchDirectory)
struct ReadToolsTests {
    /// `wait_for_events`' `kinds` enum lists exactly the production catalog's event kinds, so a kind added without its
    /// case, or a case without its kind, fails here.
    @Test func waitableKindsAreTheCatalogsEventKinds() throws {
        // Arrange
        let catalog = try AccessCatalog.production()

        // Act
        let listed = Set(WaitableKind.allCases.map(\.rawValue))

        // Assert
        #expect(listed == Set(catalog.eventKinds.map(\.name.rawValue)))
    }

    /// Each form of DC 10.2's display name reads as the sidebar shows it in English.
    @Test func roomNamesReadAsTheSidebarShowsThem() throws {
        // Arrange
        let ann = UserText("Ann")
        let ben = UserText("Ben")
        let cat = UserText("Cat")
        let names: [RoomDisplayName] = [
            .named(UserText("Design")), .alias(try RoomAlias("#design:example.org")), .heroes([ann], others: 0), .heroes([ann, ben, cat], others: 0),
            .heroes([ann, ben], others: 3), .heroes([ann], others: 1), .empty(formerMembers: []), .empty(formerMembers: [ann, ben]), .invitedBy(ann),
            .roomId(AccessWorld.room),
        ]

        // Act
        let read = names.map { UntrustedText(roomName: $0) }

        // Assert
        let expected = [
            "Design", "#design:example.org", "Ann", "Ann, Ben, and Cat", "Ann, Ben, and 3 others", "Ann and 1 other", "Empty room", "Empty room (was Ann and Ben)",
            "Invitation from Ann", AccessWorld.room.rawValue,
        ]
        #expect(read == expected.map { UntrustedText(UserText($0)) })
    }

    /// A first member event changes the membership; a join after a join changes the display name when it differs, else
    /// the avatar; a leave after a join changes the membership; no `m.relates_to` is the relation `none`, a thread is
    /// `thread`, and a relation the closed set does not name establishes none.
    @Test func memberEventFactsTellTheChangeApart() {
        // Arrange
        let first = Self.member(["membership": "join", "displayname": "Ann"], previous: nil)
        let renamed = Self.member(["membership": "join", "displayname": "Annie"], previous: ["membership": "join", "displayname": "Ann"])
        let photo = Self.member(["membership": "join", "displayname": "Ann", "avatar_url": "mxc://a/b"], previous: ["membership": "join", "displayname": "Ann"])
        let left = Self.member(["membership": "leave"], previous: ["membership": "join", "displayname": "Ann"])

        // Act
        let changes = [first, renamed, photo, left].map { ArrivalFacts(parts: $0).memberChange }
        let relations = [nil, "m.thread", "org.example.custom"].map { relation in
            ArrivalFacts(parts: Self.message(relation: relation)).relation
        }

        // Assert
        #expect(changes == [.membership, .displayName, .avatar, .membership])
        #expect(relations == [EventRelation.none, .thread, nil])
    }

    /// Only the `m.room.encryption` the store took the room's encryption settings from turns encryption on (4.10
    /// "Mid-session", `ArrivalEventParts.turnsEncryptionOn`): one sent again in a room already encrypted does not,
    /// whether its stored copy kept `unsigned.prev_content` or not (tuwunel strips it from a sync's state section, and
    /// the store keeps the first copy it received), nor does another state event that replaced nothing; a membership
    /// row's facts keep it (the breach: the fact read "no `prev_content`" as "the first", so a re-sent event stored
    /// without it ended a hidden room's subscriptions with an update).
    @Test func onlyTheEncryptionEventTheStoreTookItsSettingsFromTurnsEncryptionOn() {
        // Arrange
        let first = Self.state("m.room.encryption", ["algorithm": "m.megolm.v1.aes-sha2"], previous: nil, settings: true)
        let resent = Self.state(
            "m.room.encryption", ["algorithm": "m.megolm.v1.aes-sha2", "rotation_period_ms": 604_800_000], previous: ["algorithm": "m.megolm.v1.aes-sha2"])
        let stripped = Self.state("m.room.encryption", ["algorithm": "m.megolm.v1.aes-sha2", "rotation_period_ms": 604_800_000], previous: nil)
        let topic = Self.state("m.room.topic", ["topic": "Plans"], previous: nil)

        // Act
        let turned = [first, resent, stripped, topic].map { ArrivalFacts(parts: $0).turnsEncryptionOn }
        let fromRow = ArrivalFacts.of(first, source: .roomEvent).turnsEncryptionOn

        // Assert
        #expect(turned == [true, false, false, false])
        #expect(fromRow)
    }

    /// `get_conversation` lists admins first, then moderators, then members, and within a role who spoke last first,
    /// then those who did not speak recently by user ID.
    @Test func membersAreListedByRoleThenByWhoSpokeLast() throws {
        // Arrange
        let ann = try UserId("@ann:example.org")
        let bob = try UserId("@bob:example.org")
        let amy = try UserId("@amy:example.org")
        let carl = try UserId("@carl:example.org")
        let zed = try UserId("@zed:example.org")
        let members: [(UserId, MemberRole)] = [(zed, .member), (amy, .member), (bob, .moderator), (ann, .admin), (carl, .member)]

        // Act
        let ordered = GetConversation.ordered(members, recency: [carl: 0, zed: 1, ann: 2])

        // Assert
        #expect(ordered.map(\.0) == [ann, bob, carl, zed, amy])
    }

    /// A guest's account does not offer `search_people`, naming `account:guest`; a member's account offers every tool.
    @Test func accountOffersNameTheGuestsMissingTools() throws {
        // Arrange
        let offers = ToolOffers(try AccessCatalog.production())
        let grant = AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: .read)

        // Act
        let guest = offers.unavailable(on: grant, capabilities: AccessWorld.guest)
        let member = offers.unavailable(on: grant, capabilities: AccessWorld.member())

        // Assert
        #expect(guest.contains(ToolUnavailability(tool: "search_people", fact: .guestAccount)))
        #expect(member == [])
    }

    /// In a joined room `read_messages` is available; in a room the account is only invited to it is not, with the
    /// membership it needs as the fact.
    @Test func conversationOffersNameTheGateThatFails() throws {
        // Arrange
        let offers = ToolOffers(try AccessCatalog.production())
        let grant = AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: .read)
        let joined = try AccessWorld.joined(levels: "{}")
        let invited = try AccessWorld.joined(levels: "{}", membership: .notJoined(.invited(inviter: .notNamed)))

        // Act
        let inJoined = offers.inConversation(on: grant, capabilities: AccessWorld.member(), room: joined)
        let inInvited = offers.inConversation(on: grant, capabilities: AccessWorld.member(), room: invited)

        // Assert
        #expect(inJoined.available.contains("read_messages"))
        #expect(!inInvited.available.contains("read_messages"))
        #expect(inInvited.unavailable.contains(ToolUnavailability(tool: "read_messages", fact: GateFact(text: "membership:joined"))))
    }

    /// A wait narrowed to one conversation returns only its messages, one narrowed to one sender only theirs, and one of
    /// at most one event returns the first and a cursor from which the next wait returns the second.
    @Test func waitNarrowsToItsConversationsSendersAndCount() async throws {
        // Arrange
        let world = CommandWorld()
        let journal = MemoryJournal()
        let hub = world.hub(try AccessCatalog { ProbeMessage.self }, journal: journal)
        let other = try RoomId("!other:example.org")
        let carol = try UserId("@carol:example.org")
        let start = try await hub.wait(Self.wait(after: nil))
        journal.append(AccessWorld.aliceKey, source: .roomEvent, type: "m.room.message", room: AccessWorld.room, sender: AccessWorld.bob)
        journal.append(AccessWorld.aliceKey, source: .roomEvent, type: "m.room.message", room: other, sender: AccessWorld.bob)
        journal.append(AccessWorld.aliceKey, source: .roomEvent, type: "m.room.message", room: AccessWorld.room, sender: carol)

        // Act
        let inRoom = try await hub.wait(Self.wait(after: start.cursor, conversations: [AccessWorld.room]))
        let fromCarol = try await hub.wait(Self.wait(after: start.cursor, people: [carol]))
        let first = try await hub.wait(Self.wait(after: start.cursor, maxEvents: 1))
        let second = try await hub.wait(Self.wait(after: first.cursor, maxEvents: 1))

        // Assert
        #expect(inRoom.events.map(\.seq) == [1, 3])
        #expect(fromCarol.events.map(\.seq) == [3])
        #expect(first.events.map(\.seq) == [1])
        #expect(second.events.map(\.seq) == [2])
    }

    /// A wait of the test client on alice's first account for `message`.
    private static func wait(after: String?, conversations: Set<RoomId>? = nil, people: Set<UserId>? = nil, maxEvents: Int = EventHub.maximumEvents)
        -> EventWaitRequest
    {
        EventWaitRequest(
            client: AccessWorld.client, connection: 1, accounts: [AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: .read)],
            kinds: ["message"], includeMyOwn: false, after: after, timeout: .zero, conversations: conversations, people: people, maxEvents: maxEvents)
    }

    /// The parts of an `m.room.member` event with `content` replacing `previous`.
    private static func member(_ content: JSONObject, previous: JSONObject?) -> ArrivalEventParts {
        ArrivalEventParts(
            type: "m.room.member", stateKey: "@ann:example.org", content: .object(content), previousContent: previous.map(JSONValue.object), relation: nil,
            msgtype: nil, text: nil, replyTo: nil, threadRoot: nil, decryption: .clear, clear: .unmarked, redacted: false)
    }

    /// The parts of a state event of `type` with an empty state key and `content` replacing `previous`, read as the
    /// event the store took its room's encryption settings from when `settings`.
    private static func state(_ type: String, _ content: JSONObject, previous: JSONObject?, settings: Bool = false) -> ArrivalEventParts {
        ArrivalEventParts(
            type: type, stateKey: "", content: .object(content), previousContent: previous.map(JSONValue.object), relation: nil, msgtype: nil,
            text: nil, replyTo: nil, threadRoot: nil, decryption: .clear, clear: .unmarked, redacted: false, turnsEncryptionOn: settings)
    }

    /// The parts of a text message with `relation`.
    private static func message(relation: String?) -> ArrivalEventParts {
        ArrivalEventParts(
            type: "m.room.message", stateKey: nil, content: ["msgtype": "m.text", "body": "hi"], previousContent: nil, relation: relation,
            msgtype: "m.text", text: UserText("hi"), replyTo: nil, threadRoot: nil, decryption: .clear, clear: .unmarked, redacted: false)
    }
}
