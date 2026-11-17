@testable import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricRuntime
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Synchronization
import Testing

/// The owner's event kinds as `wait_for_events` tells them (agent access 8.3): the production catalog's kinds over a
/// journal in memory and the stored events' parts each arrival names, through the hub, so the kinds' arrival filters,
/// their derivations, the refinements, the display-name fold and the gap rule are what a real wait sees.
@Suite(.scratchDirectory)
struct EventKindsTests {
    /// Another conversation.
    static let lobby = try! RoomId("!lobby:example.org")
    /// Ann, a member of alice's conversations.
    static let ann = try! UserId("@ann:example.org")
    /// Carol, who invites alice.
    static let carol = try! UserId("@carol:example.org")

    /// An invitation recorded from its stripped state (no stored event) is an `invite` naming its inviter; a first
    /// contact's direct invitation is a `new_direct_chat`, which waiting for `invite` also returns and waiting for
    /// `new_direct_chat` returns alone; a kick of alice, another change of her own membership, is neither.
    @Test func invitationsAreInvitesAndFirstContactsNewDirectChats() async throws {
        // Arrange
        let world = EventWorld()
        let start = try await world.start()
        let kick = try EventId("$kick")
        world.append(source: .ownMembership, type: "m.room.member", room: AccessWorld.room, sender: AccessWorld.bob)
        world.append(source: .ownMembership, type: "m.room.member", room: Self.lobby, sender: Self.carol, flags: [.direct, .firstContact])
        world.append(
            source: .ownMembership, type: "m.room.member", room: AccessWorld.room, event: kick, sender: AccessWorld.bob,
            parts: Self.member(AccessWorld.alice, ["membership": "leave"], previous: ["membership": "join"]))

        // Act
        let invites = try await world.wait(after: start, kinds: ["invite"])
        let firstContacts = try await world.wait(after: start, kinds: ["new_direct_chat"])

        // Assert
        #expect(invites.events.map(\.kind.rawValue) == ["invite", "new_direct_chat"])
        #expect(invites.events.map(\.conversation) == [AccessWorld.room, Self.lobby])
        #expect(invites.events.map { Self.member($0.payload, "inviter") } == [.string(AccessWorld.bob.rawValue), .string(Self.carol.rawValue)])
        #expect(invites.events.map { Self.member($0.payload, "is_direct") } == [false, true])
        #expect(firstContacts.events.map(\.conversation) == [Self.lobby])
    }

    /// A message flagged as mentioning alice is a `mention` of kind `user` with the message, another message a
    /// `message`: waiting for `message` returns both, waiting for `mention` only the first.
    @Test func mentionsRefineMessages() async throws {
        // Arrange
        let world = EventWorld()
        let start = try await world.start()
        world.append(
            source: .roomEvent, type: "m.room.message", room: AccessWorld.room, event: try EventId("$ping"), sender: Self.ann, flags: [.mentionsMe],
            parts: Self.text("alice, look"))
        world.append(
            source: .roomEvent, type: "m.room.message", room: AccessWorld.room, event: try EventId("$chat"), sender: Self.ann, parts: Self.text("lunch?"))

        // Act
        let messages = try await world.wait(after: start, kinds: ["message"])
        let mentions = try await world.wait(after: start, kinds: ["mention"])

        // Assert
        #expect(messages.events.map(\.kind.rawValue) == ["mention", "message"])
        #expect(Self.member(messages.events.first?.payload, "mention_kind") == "user")
        #expect(messages.events.map { Self.member(Self.member($0.payload, "message"), "text_preview") } == ["alice, look", "lunch?"])
        #expect(mentions.events.map(\.eventID) == [try EventId("$ping")])
    }

    /// A rename of a joined conversation is `conversation_renamed` with the name the event replaced and the new one.
    @Test func renamesNameTheOldAndTheNewName() async throws {
        // Arrange
        let world = EventWorld()
        let start = try await world.start()
        world.append(
            source: .roomEvent, type: "m.room.name", room: AccessWorld.room, event: try EventId("$rename"), sender: Self.ann,
            parts: Self.state("m.room.name", "", ["name": "Design review"], previous: ["name": "Design"]))

        // Act
        let renamed = try await world.wait(after: start, kinds: ["conversation_renamed"])

        // Assert
        #expect(renamed.events.map(\.kind.rawValue) == ["conversation_renamed"])
        #expect(Self.member(renamed.events.first?.payload, "old_name") == "Design")
        #expect(Self.member(renamed.events.first?.payload, "new_name") == "Design review")
    }

    /// The account's store cannot be read when a rename's arrival is derived (its readers busy): the wait answers
    /// `account_unavailable` and caches nothing, so the same wait asked again returns the rename. Before, the arrival
    /// derived to no kind, was cached so, and the cursor passed it: the program never heard of the rename.
    @Test
    func anArrivalWhoseStoreCouldNotBeReadIsDerivedAgainAtTheNextWait() async throws {
        // Arrange
        let world = EventWorld()
        let start = try await world.start()
        world.append(
            source: .roomEvent, type: "m.room.name", room: AccessWorld.room, event: try EventId("$rename"), sender: Self.ann,
            parts: Self.state("m.room.name", "", ["name": "Design review"], previous: ["name": "Design"]))
        world.store.failReads(1)

        // Act
        var failure: ToolError?
        do {
            _ = try await world.wait(after: start, kinds: ["conversation_renamed"])
        } catch let error as ToolError {
            failure = error
        }
        let renamed = try await world.wait(after: start, kinds: ["conversation_renamed"])

        // Assert
        #expect(failure == .accountUnavailable(.storage))
        #expect(renamed.events.map(\.kind.rawValue) == ["conversation_renamed"])
    }

    /// Ann's change to "Annie" seen in three conversations folds into one `display_name_changed` counting three, in the
    /// place of the first; her later change to another name and Bob's change are events of their own; a leave is no
    /// display-name change, and a display-name change is no `membership_changed`.
    @Test func displayNameChangesFoldPerPersonAndName() async throws {
        // Arrange
        let world = EventWorld()
        let start = try await world.start()
        let rooms = [AccessWorld.room, Self.lobby, try RoomId("!third:example.org")]
        for (index, room) in rooms.enumerated() {
            world.append(
                source: .roomEvent, type: "m.room.member", room: room, event: try EventId("$annie-\(index)"), sender: Self.ann,
                parts: Self.member(Self.ann, ["membership": "join", "displayname": "Annie"], previous: ["membership": "join", "displayname": "Ann"]))
        }
        world.append(
            source: .roomEvent, type: "m.room.member", room: AccessWorld.room, event: try EventId("$bobby"), sender: AccessWorld.bob,
            parts: Self.member(AccessWorld.bob, ["membership": "join", "displayname": "Bobby"], previous: ["membership": "join", "displayname": "Bob"]))
        world.append(
            source: .roomEvent, type: "m.room.member", room: AccessWorld.room, event: try EventId("$anna"), sender: Self.ann,
            parts: Self.member(Self.ann, ["membership": "join", "displayname": "Anna"], previous: ["membership": "join", "displayname": "Annie"]))
        world.append(
            source: .roomEvent, type: "m.room.member", room: Self.lobby, event: try EventId("$left"), sender: Self.ann,
            parts: Self.member(Self.ann, ["membership": "leave"], previous: ["membership": "join", "displayname": "Anna"]))

        // Act
        let renames = try await world.wait(after: start, kinds: ["display_name_changed"])
        let memberships = try await world.wait(after: start, kinds: ["membership_changed"])

        // Assert
        #expect(renames.events.map(\.eventID) == [try EventId("$annie-0"), try EventId("$bobby"), try EventId("$anna")])
        #expect(renames.events.map { Self.member($0.payload, "new_name") } == ["Annie", "Bobby", "Anna"])
        #expect(renames.events.map { Self.member($0.payload, "old_name") } == ["Ann", "Bob", "Annie"])
        #expect(renames.events.map { Self.member($0.payload, "conversations_affected") } == [3, 1, 1])
        #expect(memberships.events.map(\.eventID) == [try EventId("$left")])
    }

    /// Bob removing Ann is `membership_changed` naming Ann, her membership now and before, and Bob as who made it.
    @Test func membershipChangesNameThePersonTheMembershipsAndWhoMadeThem() async throws {
        // Arrange
        let world = EventWorld()
        let start = try await world.start()
        world.append(
            source: .roomEvent, type: "m.room.member", room: AccessWorld.room, event: try EventId("$kick-ann"), sender: AccessWorld.bob,
            parts: Self.member(Self.ann, ["membership": "leave"], previous: ["membership": "join", "displayname": "Ann"]))

        // Act
        let changed = try await world.wait(after: start, kinds: ["membership_changed"])

        // Assert
        let payload = try #require(changed.events.first?.payload)
        #expect(changed.events.count == 1)
        #expect(Self.member(payload, "person") == .string(Self.ann.rawValue))
        #expect(Self.member(payload, "membership") == "leave")
        #expect(Self.member(payload, "previous_membership") == "join")
        #expect(Self.member(payload, "by") == .string(AccessWorld.bob.rawValue))
    }

    /// Alice's own profile change, which the journal records as an own membership row, is a `display_name_changed` of
    /// alice when the wait includes her own events and nothing otherwise; it is never an `invite`.
    @Test func theUsersOwnProfileChangeIsADisplayNameChange() async throws {
        // Arrange
        let world = EventWorld()
        let start = try await world.start()
        world.append(
            source: .ownMembership, type: "m.room.member", room: AccessWorld.room, event: try EventId("$me-renamed"), sender: AccessWorld.alice,
            flags: [.fromMe],
            parts: Self.member(AccessWorld.alice, ["membership": "join", "displayname": "Alice B"], previous: ["membership": "join", "displayname": "Alice"]))

        // Act
        let mine = try await world.wait(after: start, kinds: ["display_name_changed"], includeMyOwn: true)
        let others = try await world.wait(after: start, kinds: ["display_name_changed"])
        let invites = try await world.wait(after: start, kinds: ["invite"], includeMyOwn: true)

        // Assert
        #expect(mine.events.map(\.kind.rawValue) == ["display_name_changed"])
        #expect(Self.member(mine.events.first?.payload, "person") == .string(AccessWorld.alice.rawValue))
        #expect(Self.member(mine.events.first?.payload, "new_name") == "Alice B")
        #expect(others.events.isEmpty)
        #expect(invites.events.isEmpty)
    }

    /// Alice removed by Bob, banned by Bob and leaving by herself, which the journal records as own membership rows, are
    /// `membership_changed` naming her, the membership and who made it; her own leave comes back only with
    /// `include_my_own`; none of them is an `invite`, while an invitation is still one and never a membership change.
    @Test func theUsersOwnLeaveKickOrBanIsAMembershipChange() async throws {
        // Arrange
        let world = EventWorld()
        let start = try await world.start()
        world.append(
            source: .ownMembership, type: "m.room.member", room: AccessWorld.room, event: try EventId("$kicked"), sender: AccessWorld.bob,
            parts: Self.member(AccessWorld.alice, ["membership": "leave"], previous: ["membership": "join"]))
        world.append(
            source: .ownMembership, type: "m.room.member", room: Self.lobby, event: try EventId("$banned"), sender: AccessWorld.bob,
            parts: Self.member(AccessWorld.alice, ["membership": "ban"], previous: ["membership": "join"]))
        world.append(
            source: .ownMembership, type: "m.room.member", room: try RoomId("!third:example.org"), event: try EventId("$left"), sender: AccessWorld.alice,
            flags: [.fromMe], parts: Self.member(AccessWorld.alice, ["membership": "leave"], previous: ["membership": "join"]))
        world.append(
            source: .ownMembership, type: "m.room.member", room: try RoomId("!fourth:example.org"), event: try EventId("$invited"), sender: Self.carol,
            parts: Self.member(AccessWorld.alice, ["membership": "invite"], previous: nil))

        // Act
        let changes = try await world.wait(after: start, kinds: ["membership_changed"])
        let mine = try await world.wait(after: start, kinds: ["membership_changed"], includeMyOwn: true)
        let invites = try await world.wait(after: start, kinds: ["invite"], includeMyOwn: true)

        // Assert
        #expect(changes.events.map(\.eventID) == [try EventId("$kicked"), try EventId("$banned")])
        #expect(changes.events.map { Self.member($0.payload, "person") } == [.string(AccessWorld.alice.rawValue), .string(AccessWorld.alice.rawValue)])
        #expect(changes.events.map { Self.member($0.payload, "membership") } == ["leave", "ban"])
        #expect(changes.events.map { Self.member($0.payload, "by") } == [.string(AccessWorld.bob.rawValue), .string(AccessWorld.bob.rawValue)])
        #expect(mine.events.map(\.eventID) == [try EventId("$kicked"), try EventId("$banned"), try EventId("$left")])
        #expect(invites.events.map(\.eventID) == [try EventId("$invited")])
    }

    /// An encrypted reaction and an encrypted poll response whose keys have not arrived (their cleartext relations an
    /// annotation and a reference) are no `message`, so none waits for a decryption that would make it nothing; an
    /// encrypted message waiting for its key is a `message` with `pending` and no preview.
    @Test func anEncryptedReactionWaitingForItsKeyIsNoMessage() async throws {
        // Arrange
        let world = EventWorld()
        let start = try await world.start()
        world.append(
            source: .roomEvent, type: "m.room.encrypted", room: AccessWorld.room, event: try EventId("$sealed-like"), sender: Self.ann,
            flags: [.decryptionPending], parts: Self.sealed(relation: "m.annotation"))
        world.append(
            source: .roomEvent, type: "m.room.encrypted", room: AccessWorld.room, event: try EventId("$sealed-vote"), sender: Self.ann,
            flags: [.decryptionPending], parts: Self.sealed(relation: "m.reference"))
        world.append(
            source: .roomEvent, type: "m.room.encrypted", room: AccessWorld.room, event: try EventId("$sealed-message"), sender: Self.ann,
            flags: [.decryptionPending], parts: Self.sealed(relation: nil))

        // Act
        let messages = try await world.wait(after: start, kinds: ["message"])

        // Assert
        #expect(messages.events.map(\.eventID) == [try EventId("$sealed-message")])
        #expect(Self.member(Self.member(messages.events.first?.payload, "message"), "decryption") == "pending")
        #expect(Self.member(Self.member(messages.events.first?.payload, "message"), "text_preview") == nil)
    }

    /// A message decrypted from a device its owner has not cross-signed is a `message`, and a `mention` when it mentions
    /// alice, with `decryption: unverified_device` and no preview, even when its parts carry text.
    @Test func aMessageFromAnUnverifiedDeviceHasNoPreview() async throws {
        // Arrange
        let world = EventWorld()
        let start = try await world.start()
        world.append(
            source: .roomEvent, type: "m.room.encrypted", room: AccessWorld.room, event: try EventId("$unverified"), sender: Self.ann,
            parts: Self.text("secret plans", decryption: .unverifiedDevice))
        world.append(
            source: .roomEvent, type: "m.room.encrypted", room: AccessWorld.room, event: try EventId("$unverified-ping"), sender: Self.ann,
            flags: [.mentionsMe], parts: Self.text("alice, secret plans", decryption: .unverifiedDevice))

        // Act
        let messages = try await world.wait(after: start, kinds: ["message"])

        // Assert
        let carried = messages.events.map { Self.member($0.payload, "message") }
        #expect(messages.events.map(\.kind.rawValue) == ["message", "mention"])
        #expect(carried.map { Self.member($0, "decryption") } == ["unverified_device", "unverified_device"])
        #expect(carried.map { Self.member($0, "text_preview") } == [nil, nil])
        #expect(carried.map { Self.member($0, "kind") } == ["text", "text"])
    }

    /// An answer is full at `max_events`: exactly that many events with nothing more waiting is not `more`, nor are the
    /// user's own messages after them that the wait leaves out; one more event waiting is, and so is a full answer
    /// whose display-name changes fold into one event while a message waits after them.
    @Test func aFullAnswerSaysWhetherMoreEventsWait() async throws {
        // Arrange
        let world = EventWorld()
        let start = try await world.start()
        for index in 1...2 {
            world.append(
                source: .roomEvent, type: "m.room.message", room: AccessWorld.room, event: try EventId("$m\(index)"), sender: Self.ann, parts: Self.text("hi"))
        }
        world.append(
            source: .roomEvent, type: "m.room.message", room: AccessWorld.room, event: try EventId("$mine"), sender: AccessWorld.alice, flags: [.fromMe],
            parts: Self.text("me"))
        let exact = try await world.wait(after: start, kinds: ["message"], maxEvents: 2)
        world.append(
            source: .roomEvent, type: "m.room.message", room: AccessWorld.room, event: try EventId("$m3"), sender: Self.ann, parts: Self.text("hi"))
        let foldStart = try await world.start()
        for (index, room) in [AccessWorld.room, Self.lobby].enumerated() {
            world.append(
                source: .roomEvent, type: "m.room.member", room: room, event: try EventId("$annie-\(index)"), sender: Self.ann,
                parts: Self.member(Self.ann, ["membership": "join", "displayname": "Annie"], previous: ["membership": "join", "displayname": "Ann"]))
        }
        world.append(
            source: .roomEvent, type: "m.room.message", room: AccessWorld.room, event: try EventId("$after-rename"), sender: Self.ann, parts: Self.text("hi"))

        // Act
        let overflowing = try await world.wait(after: start, kinds: ["message"], maxEvents: 2)
        let folded = try await world.wait(after: foldStart, kinds: ["display_name_changed", "message"], maxEvents: 2)

        // Assert
        #expect(exact.events.count == 2)
        #expect(exact.more == false)
        #expect(overflowing.events.count == 2)
        #expect(overflowing.more == true)
        #expect(folded.events.map(\.kind.rawValue) == ["display_name_changed"])
        #expect(folded.more == true)
    }

    /// A gap, which has no sender, reaches a wait narrowed to Bob's messages as `messages_missing`; a wait narrowed to
    /// another conversation does not see it.
    @Test func aGapReachesAWaitNarrowedToPeople() async throws {
        // Arrange
        let world = EventWorld()
        let start = try await world.start()
        world.append(source: .gap, type: "", room: AccessWorld.room)
        world.append(
            source: .roomEvent, type: "m.room.message", room: AccessWorld.room, event: try EventId("$ann-says"), sender: Self.ann, parts: Self.text("hi"))

        // Act
        let fromBob = try await world.wait(after: start, kinds: ["message"], people: [AccessWorld.bob])
        let elsewhere = try await world.wait(after: start, kinds: ["message"], conversations: [Self.lobby])

        // Assert
        #expect(fromBob.events.map(\.kind.rawValue) == ["messages_missing"])
        #expect(fromBob.events.map(\.conversation) == [AccessWorld.room])
        #expect(elsewhere.events.isEmpty)
    }

    /// The member `key` of the object `value`, `nil` when absent or when `value` is no object.
    static func member(_ value: JSONValue?, _ key: String) -> JSONValue? {
        guard case .object(let object)? = value else {
            return nil
        }
        return object[JSONKey(key)]
    }

    /// The parts of `target`'s member event with `content` replacing `previous`.
    static func member(_ target: UserId, _ content: JSONObject, previous: JSONObject?) -> ArrivalEventParts {
        state("m.room.member", target.rawValue, content, previous: previous)
    }

    /// The parts of a state event.
    static func state(_ type: String, _ key: String, _ content: JSONObject, previous: JSONObject?) -> ArrivalEventParts {
        ArrivalEventParts(
            type: type, stateKey: key, content: .object(content), previousContent: previous.map(JSONValue.object), relation: nil, msgtype: nil, text: nil,
            replyTo: nil, threadRoot: nil, decryption: .clear, clear: .unmarked, redacted: false)
    }

    /// The parts of a text message, clear unless `decryption` says otherwise.
    static func text(_ body: String, decryption: ArrivalDecryption = .clear) -> ArrivalEventParts {
        ArrivalEventParts(
            type: "m.room.message", stateKey: nil, content: ["msgtype": "m.text", "body": .string(body)], previousContent: nil, relation: nil, msgtype: "m.text",
            text: UserText(body), replyTo: nil, threadRoot: nil, decryption: decryption, clear: .unmarked, redacted: false)
    }

    /// The parts of an encrypted event whose key has not arrived, with the cleartext relation `relation`.
    static func sealed(relation: String?) -> ArrivalEventParts {
        ArrivalEventParts(
            type: "m.room.encrypted", stateKey: nil, content: nil, previousContent: nil, relation: relation, msgtype: nil, text: nil, replyTo: nil,
            threadRoot: nil, decryption: .pending, clear: .unmarked, redacted: false)
    }
}

/// Alice's journal in memory, the stored events its rows name, and a hub of the production catalog over them.
private final class EventWorld: Sendable {
    /// The journal.
    let journal: MemoryJournal
    /// The stored events' parts.
    let store: StoredParts
    /// The hub.
    let hub: EventHub

    /// A world with an empty journal.
    init() {
        let commands = CommandWorld()
        let journal = MemoryJournal()
        let store = StoredParts()
        self.journal = journal
        self.store = store
        hub = EventHub(
            catalog: try! AccessCatalog.production(), journal: journal, ignored: MemoryIgnored(), visibility: MemoryVisibility(),
            reads: { StoredPartsReads(account: $0, store: store) }, keys: FixedKeys(), time: commands.time.timeSource)
    }

    /// Appends a row of alice's journal, its facts read from `parts` as the production reader reads them from the store,
    /// and keeps `parts` as the stored event.
    func append(
        source: ArrivalSource, type: String, room: RoomId, event: EventId? = nil, sender: UserId? = nil, flags: [ArrivalFlag] = [],
        parts: ArrivalEventParts? = nil
    ) {
        if let event, let parts {
            store.set(event, parts)
        }
        journal.append(
            AccessWorld.aliceKey, source: source, type: type, room: room, event: event, sender: sender, flags: flags, facts: ArrivalFacts.of(parts, source: source))
    }

    /// The cursor of a wait from now.
    func start() async throws -> String {
        try await hub.wait(request(after: nil, kinds: ["message"], includeMyOwn: false, conversations: nil, people: nil)).cursor
    }

    /// A wait after `cursor` that answers at once, with at most `maxEvents` events.
    func wait(
        after cursor: String, kinds: Set<EventKindName>, includeMyOwn: Bool = false, conversations: Set<RoomId>? = nil, people: Set<UserId>? = nil,
        maxEvents: Int = EventHub.maximumEvents
    ) async throws -> EventWaitResult {
        try await hub.wait(
            request(after: cursor, kinds: kinds, includeMyOwn: includeMyOwn, conversations: conversations, people: people, maxEvents: maxEvents))
    }

    /// A wait of the test client on alice's account.
    private func request(
        after: String?, kinds: Set<EventKindName>, includeMyOwn: Bool, conversations: Set<RoomId>?, people: Set<UserId>?,
        maxEvents: Int = EventHub.maximumEvents
    ) -> EventWaitRequest {
        EventWaitRequest(
            client: AccessWorld.client, connection: 1, accounts: [AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: .read)],
            kinds: kinds, includeMyOwn: includeMyOwn, after: after, timeout: .zero, conversations: conversations, people: people, maxEvents: maxEvents)
    }
}

/// Stored events' parts by event, which a test writes before appending the row that names the event.
private final class StoredParts: Sendable {
    /// The parts.
    private let parts = Mutex<[EventId: ArrivalEventParts]>([:])

    /// Stores `value` as `event`'s parts.
    func set(_ event: EventId, _ value: ArrivalEventParts) {
        parts.withLock { $0[event] = value }
    }

    /// How many reads still fail.
    private let failing = Mutex(0)

    /// Fails the next `count` reads, as a busy store would.
    func failReads(_ count: Int) {
        failing.withLock { $0 = count }
    }

    /// The parts of `event`; throws while reads fail.
    func get(_ event: EventId) throws(ToolError) -> ArrivalEventParts? {
        let fails = failing.withLock { remaining -> Bool in
            guard remaining > 0 else {
                return false
            }
            remaining -= 1
            return true
        }
        if fails {
            throw .accountUnavailable(.storage)
        }
        return parts.withLock { $0[event] }
    }
}

/// The derivation reads over `StoredParts`.
private struct StoredPartsReads: DerivationReads {
    /// The account.
    let account: AccountKey
    /// The stored parts.
    let store: StoredParts

    /// The stored parts of `id`.
    func event(_ id: EventId) async throws(ToolError) -> ArrivalEventParts? {
        try store.get(id)
    }
}
