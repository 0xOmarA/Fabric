import FabricAPI
import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestServer
import Foundation
import Testing

/// The rules of `ServerModel`'s typing, redaction, tag, knock, upgrade and room-version routes, each checked against
/// tuwunel as the rest of FakeServerModelInteropTests: one scenario on the model and on a `ServerFarm` tenant, the same
/// facts expected from both.
extension FakeServerModelInteropTests {
    /// Typing: a start reaches the room's members' next `/sync` as `m.typing` (the typist's own too) and an initial
    /// `/sync`, a stop reaches it with nobody typing, and a `/sync` after no change has no `m.typing`; typing for another
    /// user and typing in a room the caller is not joined to are 403 `M_FORBIDDEN`, `typing: true` without `timeout`
    /// 400 `M_BAD_JSON`.
    @Test func typingReachesTheMembersNextSyncUntilItStops() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: false)

        // Act
        let model = try await Self.typingFacts(on: ModelRuleServer())
        let real = try await Self.typingFacts(on: tuwunel)

        // Assert
        let expected = [
            "start: 200", "bob sees: alice", "alice sees: alice", "typing for another user: 403 M_FORBIDDEN",
            "not joined: 403 M_FORBIDDEN", "no timeout: 400 M_BAD_JSON", "initial sync: alice", "stop: 200",
            "bob sees the stop: nobody", "after no change: no typing event",
        ]
        #expect(model == expected)
        #expect(real == expected)
    }

    /// Redaction: a sender redacts its own message, which keeps no content and names the redaction in
    /// `unsigned.redacted_because`, and gives the sender no `transaction_id` any more, in `/messages` or an initial
    /// `/sync`, so a client cannot match its local echo to a redacted event; the redaction carries `redacts` at the top level and in its content with the reason,
    /// and no `transaction_id`; the same transaction again writes another redaction; a member without the power cannot
    /// redact another's message or an unknown event, the creator can; nobody redacts `m.room.create`; a redacted member
    /// event keeps its membership; a user who is not joined is 403 `M_FORBIDDEN`, and a room the server does not hold
    /// 500 `M_UNKNOWN`. An `m.room.redaction` sent through `/send` with `redacts` in its content (a guest's way, EI S13)
    /// redacts its target the same way, carries `redacts` at the top level and its `transaction_id` to the sender, and
    /// the same transaction again answers the same event; a member cannot redact another's message that way either.
    @Test func redactionFollowsThePowerLevelsAndStripsTheEvent() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: false)

        // Act
        let model = try await Self.redactionFacts(on: ModelRuleServer())
        let real = try await Self.redactionFacts(on: tuwunel)

        // Assert
        let expected = [
            "own message: 200", "redacted content: none", "redacted because names the redaction: true",
            "redacted event transaction id for the sender: messages none, initial sync none",
            "redaction: redacts true, content redacts true, reason oops, transaction id none",
            "same transaction again: 200, another event true", "another's message by a member: 403 M_FORBIDDEN",
            "another's message by the creator: 200", "unknown event by a member: 403 M_FORBIDDEN", "unknown event by the creator: 200",
            "create event: 403 M_FORBIDDEN", "member event: 200", #"member event after: {"membership":"join"}"#,
            "not joined: 403 M_FORBIDDEN", "room not held: 500 M_UNKNOWN",
            "through send: 200, redacted content none, redacted because names it true",
            "sent redaction: redacts true, content redacts true, transaction id s1", "through send again: 200, same event true",
            "another's message through send by a member: 403 M_FORBIDDEN",
        ]
        #expect(model == expected)
        #expect(real == expected)
    }

    /// Tags: a room without tags reads none; tags set with an order or none read back in name order, with no member but
    /// `order` kept, and reach the next `/sync` as the room's `m.tag`, which the room account-data route reads too; a
    /// removal, also of a tag never set, writes the rest; a request on another user's path acts on the caller's own tags;
    /// an `order` that is not a number is 400 `M_BAD_JSON`.
    @Test func tagsAreTheRoomsMTagAndReachTheNextSync() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: false)

        // Act
        let model = try await Self.tagFacts(on: ModelRuleServer())
        let real = try await Self.tagFacts(on: tuwunel)

        // Assert
        let tags = "m.favourite order=0.25,m.lowpriority order=0.5,u.work -"
        let expected = [
            "never tagged: none", "favourite: 200", "user tag: 200", "low priority with another member: 200", "read: \(tags)",
            "next sync: m.tag \(tags)", "remove: 200", "remove one never set: 200", "read after: m.favourite order=0.25,u.work -",
            "account data read: m.favourite order=0.25,u.work -", "another user's path: 200", "on the caller's own: u.other -",
            "the path's user unchanged: m.favourite order=0.25,u.work -", "order not a number: 400 M_BAD_JSON",
        ]
        #expect(model == expected)
        #expect(real == expected)
    }

    /// Knocking: a knock on a room with the `knock` join rule writes the knocker's `knock` membership with its reason
    /// and lists the room in the knocker's next `/sync` under `rooms.knock` once, with the stripped state from before the
    /// knock and the knock itself; a repeat is answered and writes nothing; a knocker cannot join; an invite accepts the
    /// knock, a kick denies it, and the knocker's own leave withdraws it with a leave event, listing the room under
    /// `rooms.leave` and no longer under `rooms.knock`; a joined user, a room with another join rule and a version 6 room
    /// are 403 `M_FORBIDDEN`, a version 7 room takes a knock, and a room or an alias the server does not hold is 404
    /// `M_NOT_FOUND`.
    @Test func knockingFollowsTheJoinRuleAndTheRoomVersion() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: false)

        // Act
        let model = try await Self.knockFacts(on: ModelRuleServer())
        let real = try await Self.knockFacts(on: tuwunel)

        // Assert
        let expected = [
            "knock: 200, names the room true", "membership: knock, reason let me in",
            "knock section: m.room.create -,m.room.join_rules -,m.room.member knocker",
            "listed again: false", "knock again: 200, knocks written 1", "join while knocking: 403 M_FORBIDDEN",
            "accept: invite 200, join 200", "deny: knock 200, kick 200, left true",
            "withdraw: knock 200, leave 200, membership leave, left true, knock listed false", "joined user: 403 M_FORBIDDEN",
            "invite-only room: 403 M_FORBIDDEN", "version 6 room: 403 M_FORBIDDEN", "version 7 room: 200",
            "unknown room: 404 M_NOT_FOUND", "unknown alias: 404 M_NOT_FOUND",
        ]
        #expect(model == expected)
        #expect(real == expected)
    }

    /// An invite's stripped state is the room as it stood when the invite was written, which tuwunel stores with the
    /// invite: a room renamed and encrypted after Bob's invite still shows Bob the old name and no encryption, while
    /// Carol, invited after the change, sees the new name and the encryption; each sees the own invite last.
    @Test func inviteStateIsTheRoomAsItStoodAtTheInvite() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: false)

        // Act
        let model = try await Self.inviteTimeFacts(on: ModelRuleServer())
        let real = try await Self.inviteTimeFacts(on: tuwunel)

        // Assert
        let expected = [
            "invited before the change: name before, encryption none, last own invite true",
            "invited after the change: name after, encryption m.megolm.v1.aes-sha2, last own invite true",
        ]
        #expect(model == expected)
        #expect(real == expected)
    }

    /// Room upgrade: refused to a user who is not joined or lacks the tombstone's level, for an unsupported or missing
    /// version; the creator's upgrade tombstones the old room, raises its `events_default` and `invite` to 50, and makes
    /// a successor naming its predecessor with the old room's state, the creator its only member, whose invite-only join
    /// rule refuses the old room's other member; a version 11 room's successor of version 12 drops the creator from
    /// `users` and needs 150 for the tombstone; a version 10 successor of a version 12 room names the server, its creator
    /// and the old room's latest event, and lists the creator at 1000.
    @Test func roomUpgradeTombstonesTheRoomAndMovesItsStateToTheSuccessor() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: false)

        // Act
        let model = try await Self.roomUpgradeFacts(on: ModelRuleServer())
        let real = try await Self.roomUpgradeFacts(on: tuwunel)

        // Assert
        let expected = [
            "not joined: 403 M_FORBIDDEN", "without the level: 403 M_FORBIDDEN", "unsupported version: 400 M_UNSUPPORTED_ROOM_VERSION",
            "no version: 400 M_BAD_JSON", "upgrade: 200",
            "tombstone: names the successor true, body This room has been upgraded., by the upgrader true",
            "old room locked: events_default 50, invite 50",
            "successor create: version 12, predecessor is the old room true, predecessor event none, creator none",
            "successor state: m.room.create,m.room.guest_access,m.room.history_visibility,m.room.join_rules,m.room.member,m.room.name,m.room.power_levels,m.room.topic",
            "successor members: upgrader join", "successor power levels: tombstone 150, upgrader listed none",
            "old member joins the successor: 403 M_FORBIDDEN", "from version 11: 200, tombstone 150, upgrader listed none",
            "to version 10: 200, names the server true, creator is the upgrader true, predecessor event is the latest true, upgrader listed 1000",
        ]
        #expect(model == expected)
        #expect(real == expected)
    }

    /// `createRoom`'s `room_version`: a version 7 room names the server in its ID and the creator in its create event and
    /// lists the creator at 100 with the tombstone at 100; a version 11 room names no creator in its create event; a
    /// version the server does not serve is 400 `M_UNSUPPORTED_ROOM_VERSION`.
    @Test func createRoomMakesTheRequestedRoomVersion() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: false)

        // Act
        let model = try await Self.roomVersionFacts(on: ModelRuleServer())
        let real = try await Self.roomVersionFacts(on: tuwunel)

        // Assert
        let expected = [
            "version 7: room_version 7, names the server true, creator named true, creator listed 100, tombstone 100",
            "version 11: room_version 11, names the server true, creator named false, creator listed 100, tombstone 100",
            "version 99: 400 M_UNSUPPORTED_ROOM_VERSION",
        ]
        #expect(model == expected)
        #expect(real == expected)
    }

    /// The facts of `typingReachesTheMembersNextSyncUntilItStops` on `server`.
    static func typingFacts(on server: some RuleServer) async throws -> [String] {
        let alice = try await server.user("alice")
        let bob = try await server.user("bob")
        let stranger = try await server.user("stranger")
        let room = try await server.createRoom(alice, ["invite": [.string(bob.userId)]])
        let roomPath = "rooms/\(RulePath.segment(room))"
        _ = try await server.call(.post, "\(roomPath)/join", body: [:], as: bob)
        let bobSince = try await server.since(bob)
        let aliceSince = try await server.since(alice)
        func typing(_ account: RuleAccount) -> String {
            "\(roomPath)/typing/\(RulePath.segment(account.userId))"
        }
        func typers(_ sync: RuleAnswer) -> String {
            let events = sync.json.field("rooms")?.field("join")?.field(room)?.field("ephemeral")?.field("events")?.arrayElements ?? []
            guard let event = events.first(where: { $0.field("type")?.textValue == "m.typing" }) else {
                return "no typing event"
            }
            let names = (event.field("content")?.field("user_ids")?.arrayElements ?? []).compactMap(\.textValue).map { user in
                user == alice.userId ? "alice" : user == bob.userId ? "bob" : "someone"
            }
            return names.isEmpty ? "nobody" : names.joined(separator: ",")
        }
        var facts = ["start: " + (try await server.call(.put, typing(alice), body: ["typing": true, "timeout": 30000], as: alice)).outcome]
        let bobSees = try await server.sync(bob, since: bobSince)
        facts.append("bob sees: " + typers(bobSees))
        facts.append("alice sees: " + typers(try await server.sync(alice, since: aliceSince)))
        facts.append("typing for another user: " + (try await server.call(.put, typing(bob), body: ["typing": true, "timeout": 30000], as: alice)).outcome)
        facts.append("not joined: " + (try await server.call(.put, typing(stranger), body: ["typing": true, "timeout": 30000], as: stranger)).outcome)
        facts.append("no timeout: " + (try await server.call(.put, typing(alice), body: ["typing": true], as: alice)).outcome)
        facts.append("initial sync: " + typers(try await server.sync(bob, since: nil)))
        facts.append("stop: " + (try await server.call(.put, typing(alice), body: ["typing": false], as: alice)).outcome)
        let stopSeen = try await server.sync(bob, since: bobSees.json.field("next_batch")?.textValue)
        facts.append("bob sees the stop: " + typers(stopSeen))
        try await server.wake(bob, step: "after the stop")
        facts.append("after no change: " + typers(try await server.sync(bob, since: stopSeen.json.field("next_batch")?.textValue)))
        server.endHeldRequests()
        return facts
    }

    /// The facts of `redactionFollowsThePowerLevelsAndStripsTheEvent` on `server`.
    static func redactionFacts(on server: some RuleServer) async throws -> [String] {
        let alice = try await server.user("alice")
        let bob = try await server.user("bob")
        let stranger = try await server.user("stranger")
        let room = try await server.createRoom(alice, ["invite": [.string(bob.userId)]])
        let roomPath = "rooms/\(RulePath.segment(room))"
        _ = try await server.call(.post, "\(roomPath)/join", body: [:], as: bob)
        func send(_ text: String, as account: RuleAccount) async throws -> String {
            try await server.call(.put, "\(roomPath)/send/m.room.message/\(text)", body: ["body": .string(text)], as: account)
                .json.field("event_id")?.textValue ?? ""
        }
        func redact(_ event: String, _ transaction: String, as account: RuleAccount, in path: String? = nil) async throws -> RuleAnswer {
            try await server.call(
                .put, "\(path ?? roomPath)/redact/\(RulePath.segment(event))/\(transaction)", body: ["reason": "oops"], as: account)
        }
        func event(_ id: String) async throws -> JSONValue? {
            let page = try await server.call(.get, "\(roomPath)/messages", query: ["dir": "b", "limit": "50"], body: nil, as: alice)
            return page.json.field("chunk")?.arrayElements?.first { $0.field("event_id")?.textValue == id }
        }
        let mine = try await send("m1", as: bob)
        let second = try await send("m2", as: bob)
        let theirs = try await send("a1", as: alice)
        let bobSince = try await server.since(bob)
        let own = try await redact(mine, "r1", as: bob)
        let redactionId = own.json.field("event_id")?.textValue ?? ""
        var facts = ["own message: " + own.outcome]
        let redacted = try await event(mine)
        let content = redacted?.field("content").map(Self.keys) ?? "missing"
        facts.append("redacted content: " + (content.isEmpty ? "none" : content))
        let because = redacted?.field("unsigned")?.field("redacted_because")?.field("event_id")?.textValue
        facts.append("redacted because names the redaction: \(because == redactionId)")
        func ownTransaction(in events: JSONValue?) -> String {
            guard let own = events?.arrayElements?.first(where: { $0.field("event_id")?.textValue == mine }) else {
                return "missing"
            }
            return own.field("unsigned")?.field("transaction_id")?.textValue ?? "none"
        }
        let bobPage = try await server.call(.get, "\(roomPath)/messages", query: ["dir": "b", "limit": "50"], body: nil, as: bob)
        let bobInitial = try await server.sync(bob, since: nil).json.field("rooms")?.field("join")?.field(room)?.field("timeline")
        facts.append(
            "redacted event transaction id for the sender: messages \(ownTransaction(in: bobPage.json.field("chunk"))), "
                + "initial sync \(ownTransaction(in: bobInitial?.field("events")))")
        let timeline = try await server.sync(bob, since: bobSince).json.field("rooms")?.field("join")?.field(room)?.field("timeline")
        let redaction = timeline?.field("events")?.arrayElements?.first { $0.field("event_id")?.textValue == redactionId }
        facts.append(
            "redaction: redacts \(redaction?.field("redacts")?.textValue == mine), content redacts \(redaction?.field("content")?.field("redacts")?.textValue == mine), "
                + "reason \(redaction?.field("content")?.field("reason")?.textValue ?? "none"), "
                + "transaction id \(redaction?.field("unsigned")?.field("transaction_id")?.textValue ?? "none")")
        let again = try await redact(mine, "r1", as: bob)
        facts.append("same transaction again: \(again.outcome), another event \(again.json.field("event_id")?.textValue != redactionId)")
        facts.append("another's message by a member: " + (try await redact(theirs, "r2", as: bob)).outcome)
        facts.append("another's message by the creator: " + (try await redact(second, "r3", as: alice)).outcome)
        facts.append("unknown event by a member: " + (try await redact("$unknown", "r4", as: bob)).outcome)
        facts.append("unknown event by the creator: " + (try await redact("$unknown", "r5", as: alice)).outcome)
        let create = try await server.call(.get, "\(roomPath)/state/m.room.create/", query: ["format": "event"], body: nil, as: alice)
        facts.append("create event: " + (try await redact(create.json.field("event_id")?.textValue ?? "", "r6", as: alice)).outcome)
        let member = try await server.call(
            .get, "\(roomPath)/state/m.room.member/\(RulePath.segment(bob.userId))", query: ["format": "event"], body: nil, as: alice)
        let memberId = member.json.field("event_id")?.textValue ?? ""
        facts.append("member event: " + (try await redact(memberId, "r7", as: alice)).outcome)
        facts.append("member event after: " + Self.canonical(try await event(memberId)?.field("content")))
        facts.append("not joined: " + (try await redact(theirs, "r8", as: stranger)).outcome)
        let unheld = "rooms/\(RulePath.segment("!" + String(repeating: "A", count: 43)))"
        facts.append("room not held: " + (try await redact("$unknown", "r9", as: bob, in: unheld)).outcome)
        let viaSend = try await send("m3", as: bob)
        let sendSince = try await server.since(bob)
        func sendRedaction(of target: String, _ transaction: String, as account: RuleAccount) async throws -> RuleAnswer {
            try await server.call(
                .put, "\(roomPath)/send/m.room.redaction/\(transaction)", body: ["redacts": .string(target), "reason": "oops"],
                as: account)
        }
        let sent = try await sendRedaction(of: viaSend, "s1", as: bob)
        let sentId = sent.json.field("event_id")?.textValue ?? ""
        let sentTarget = try await event(viaSend)
        let sentContent = sentTarget?.field("content").map(Self.keys) ?? "missing"
        let sentBecause = sentTarget?.field("unsigned")?.field("redacted_because")?.field("event_id")?.textValue
        facts.append(
            "through send: \(sent.outcome), redacted content \(sentContent.isEmpty ? "none" : sentContent), "
                + "redacted because names it \(sentBecause == sentId)")
        let sentTimeline = try await server.sync(bob, since: sendSince).json.field("rooms")?.field("join")?.field(room)?.field("timeline")
        let sentRedaction = sentTimeline?.field("events")?.arrayElements?.first { $0.field("event_id")?.textValue == sentId }
        facts.append(
            "sent redaction: redacts \(sentRedaction?.field("redacts")?.textValue == viaSend), "
                + "content redacts \(sentRedaction?.field("content")?.field("redacts")?.textValue == viaSend), "
                + "transaction id \(sentRedaction?.field("unsigned")?.field("transaction_id")?.textValue ?? "none")")
        let sentAgain = try await sendRedaction(of: viaSend, "s1", as: bob)
        facts.append("through send again: \(sentAgain.outcome), same event \(sentAgain.json.field("event_id")?.textValue == sentId)")
        facts.append("another's message through send by a member: " + (try await sendRedaction(of: theirs, "s2", as: bob)).outcome)
        return facts
    }

    /// The facts of `tagsAreTheRoomsMTagAndReachTheNextSync` on `server`.
    static func tagFacts(on server: some RuleServer) async throws -> [String] {
        let alice = try await server.user("alice")
        let bob = try await server.user("bob")
        let room = try await server.createRoom(bob)
        let since = try await server.since(bob)
        func tags(of account: RuleAccount) -> String {
            "user/\(RulePath.segment(account.userId))/rooms/\(RulePath.segment(room))/tags"
        }
        func describe(_ content: JSONValue?) -> String {
            let tags = content?.field("tags")?.objectMembers ?? []
            guard !tags.isEmpty else {
                return "none"
            }
            return tags.map { tag in
                let members = (tag.value.objectMembers ?? []).map { member -> String in
                    if case .number(let number) = member.value {
                        return "\(member.key.rawValue)=\(number.double())"
                    }
                    return "\(member.key.rawValue)=\(Self.canonical(member.value))"
                }
                return "\(tag.key.rawValue) \(members.isEmpty ? "-" : members.joined(separator: "+"))"
            }.sorted().joined(separator: ",")
        }
        let quarter = JSONValue.number(try JSONNumber("0.25"))
        let half = JSONValue.number(try JSONNumber("0.5"))
        var facts = ["never tagged: " + describe(try await server.call(.get, tags(of: bob), as: bob).json)]
        facts.append("favourite: " + (try await server.call(.put, "\(tags(of: bob))/m.favourite", body: ["order": quarter], as: bob)).outcome)
        facts.append("user tag: " + (try await server.call(.put, "\(tags(of: bob))/u.work", body: [:], as: bob)).outcome)
        facts.append(
            "low priority with another member: "
                + (try await server.call(.put, "\(tags(of: bob))/m.lowpriority", body: ["order": half, "colour": "red"], as: bob)).outcome)
        facts.append("read: " + describe(try await server.call(.get, tags(of: bob), as: bob).json))
        let next = try await server.sync(bob, since: since)
        let roomData = next.json.field("rooms")?.field("join")?.field(room)?.field("account_data")
        let tagEvent = roomData?.field("events")?.arrayElements?.first { $0.field("type")?.textValue == "m.tag" }
        facts.append("next sync: \(Self.types(roomData)) " + describe(tagEvent?.field("content")))
        facts.append("remove: " + (try await server.call(.delete, "\(tags(of: bob))/m.lowpriority", as: bob)).outcome)
        facts.append("remove one never set: " + (try await server.call(.delete, "\(tags(of: bob))/m.nothing", as: bob)).outcome)
        facts.append("read after: " + describe(try await server.call(.get, tags(of: bob), as: bob).json))
        let accountData = "user/\(RulePath.segment(bob.userId))/rooms/\(RulePath.segment(room))/account_data/m.tag"
        facts.append("account data read: " + describe(try await server.call(.get, accountData, as: bob).json))
        facts.append("another user's path: " + (try await server.call(.put, "\(tags(of: bob))/u.other", body: [:], as: alice)).outcome)
        facts.append("on the caller's own: " + describe(try await server.call(.get, tags(of: alice), as: alice).json))
        facts.append("the path's user unchanged: " + describe(try await server.call(.get, tags(of: bob), as: bob).json))
        facts.append("order not a number: " + (try await server.call(.put, "\(tags(of: bob))/u.bad", body: ["order": "high"], as: bob)).outcome)
        return facts
    }

    /// The facts of `knockingFollowsTheJoinRuleAndTheRoomVersion` on `server`.
    static func knockFacts(on server: some RuleServer) async throws -> [String] {
        let alice = try await server.user("alice")
        let bob = try await server.user("bob")
        let carol = try await server.user("carol")
        let dave = try await server.user("dave")
        let knockRule: JSONValue = [["type": "m.room.join_rules", "content": ["join_rule": "knock"]]]
        let room = try await server.createRoom(alice, ["initial_state": knockRule])
        let roomPath = "rooms/\(RulePath.segment(room))"
        let since = try await server.since(bob)
        func knock(_ target: String, as account: RuleAccount) async throws -> RuleAnswer {
            try await server.call(.post, "knock/\(RulePath.segment(target))", body: ["reason": "let me in"], as: account)
        }
        func knocks() async throws -> Int {
            let page = try await server.call(.get, "\(roomPath)/messages", query: ["dir": "b", "limit": "50"], body: nil, as: alice)
            return (page.json.field("chunk")?.arrayElements ?? []).filter {
                $0.field("state_key")?.textValue == bob.userId && $0.field("content")?.field("membership")?.textValue == "knock"
            }.count
        }
        let knocked = try await knock(room, as: bob)
        var facts = ["knock: \(knocked.outcome), names the room \(knocked.json.field("room_id")?.textValue == room)"]
        let member = try await server.call(.get, "\(roomPath)/state/m.room.member/\(RulePath.segment(bob.userId))", as: alice).json
        facts.append(
            "membership: \(member.field("membership")?.textValue ?? "none"), reason \(member.field("reason")?.textValue ?? "none")")
        let next = try await server.sync(bob, since: since)
        let state = next.json.field("rooms")?.field("knock")?.field(room)?.field("knock_state")?.field("events")?.arrayElements ?? []
        let labels = state.map { event -> String in
            let key = event.field("state_key")?.textValue ?? ""
            return "\(event.field("type")?.textValue ?? "?") \(key == bob.userId ? "knocker" : key.isEmpty ? "-" : "someone")"
        }
        facts.append("knock section: " + labels.joined(separator: ","))
        try await server.wake(bob, step: "after the knock")
        let after = try await server.sync(bob, since: next.json.field("next_batch")?.textValue)
        facts.append("listed again: \(after.json.field("rooms")?.field("knock")?.field(room) != nil)")
        let again = try await knock(room, as: bob)
        facts.append("knock again: \(again.outcome), knocks written \(try await knocks())")
        facts.append("join while knocking: " + (try await server.call(.post, "\(roomPath)/join", body: [:], as: bob)).outcome)
        let invite = try await server.call(.post, "\(roomPath)/invite", body: ["user_id": .string(bob.userId)], as: alice)
        let join = try await server.call(.post, "\(roomPath)/join", body: [:], as: bob)
        facts.append("accept: invite \(invite.status), join \(join.status)")
        let carolKnock = try await knock(room, as: carol)
        let carolSince = try await server.since(carol)
        let kick = try await server.call(.post, "\(roomPath)/kick", body: ["user_id": .string(carol.userId)], as: alice)
        let carolAfter = try await server.sync(carol, since: carolSince)
        facts.append(
            "deny: knock \(carolKnock.status), kick \(kick.status), left \(carolAfter.json.field("rooms")?.field("leave")?.field(room) != nil)")
        let daveSince = try await server.since(dave)
        let daveKnock = try await knock(room, as: dave)
        let withdrawal = try await server.call(.post, "\(roomPath)/leave", body: [:], as: dave)
        let daveMember = try await server.call(.get, "\(roomPath)/state/m.room.member/\(RulePath.segment(dave.userId))", as: alice).json
        let daveRooms = try await server.sync(dave, since: daveSince).json.field("rooms")
        facts.append(
            "withdraw: knock \(daveKnock.status), leave \(withdrawal.status), membership \(daveMember.field("membership")?.textValue ?? "none"), "
                + "left \(daveRooms?.field("leave")?.field(room) != nil), knock listed \(daveRooms?.field("knock")?.field(room) != nil)")
        facts.append("joined user: " + (try await knock(room, as: alice)).outcome)
        let inviteOnly = try await server.createRoom(alice)
        facts.append("invite-only room: " + (try await knock(inviteOnly, as: carol)).outcome)
        let version6 = try await server.createRoom(alice, ["room_version": "6", "initial_state": knockRule])
        facts.append("version 6 room: " + (try await knock(version6, as: carol)).outcome)
        let version7 = try await server.createRoom(alice, ["room_version": "7", "initial_state": knockRule])
        facts.append("version 7 room: " + (try await knock(version7, as: carol)).outcome)
        facts.append("unknown room: " + (try await knock("!" + String(repeating: "A", count: 43), as: carol)).outcome)
        let serverName = String(carol.userId.drop(while: { $0 != ":" }).dropFirst())
        facts.append("unknown alias: " + (try await knock("#\(server.unique("nosuchalias")):\(serverName)", as: carol)).outcome)
        server.endHeldRequests()
        return facts
    }

    /// The facts of `inviteStateIsTheRoomAsItStoodAtTheInvite` on `server`: Alice names a room `before` and invites
    /// Bob, renames it `after`, turns on encryption and invites Carol; each invitee's next `/sync` shows its invite state.
    static func inviteTimeFacts(on server: some RuleServer) async throws -> [String] {
        let alice = try await server.user("alice")
        let bob = try await server.user("bob")
        let carol = try await server.user("carol")
        let room = try await server.createRoom(alice, ["name": "before"])
        let roomPath = "rooms/\(RulePath.segment(room))"
        let bobSince = try await server.since(bob)
        let carolSince = try await server.since(carol)
        _ = try await server.call(.post, "\(roomPath)/invite", body: ["user_id": .string(bob.userId)], as: alice)
        _ = try await server.call(.put, "\(roomPath)/state/m.room.name/", body: ["name": "after"], as: alice)
        _ = try await server.call(
            .put, "\(roomPath)/state/m.room.encryption/", body: ["algorithm": "m.megolm.v1.aes-sha2"], as: alice)
        _ = try await server.call(.post, "\(roomPath)/invite", body: ["user_id": .string(carol.userId)], as: alice)
        var facts: [String] = []
        for invitee in [InviteeCase(label: "invited before the change", account: bob, since: bobSince),
                        InviteeCase(label: "invited after the change", account: carol, since: carolSince)] {
            let answer = try await server.sync(invitee.account, since: invitee.since)
            let stripped =
                answer.json.field("rooms")?.field("invite")?.field(room)?.field("invite_state")?.field("events")?.arrayElements ?? []
            let name = stripped.first { $0.field("type")?.textValue == "m.room.name" }?.field("content")?.field("name")?.textValue
            let encryption = stripped.first { $0.field("type")?.textValue == "m.room.encryption" }?.field("content")?.field("algorithm")?
                .textValue
            let last = stripped.last
            let ownInvite =
                last?.field("state_key")?.textValue == invitee.account.userId
                && last?.field("content")?.field("membership")?.textValue == "invite"
            facts.append(
                "\(invitee.label): name \(name ?? "none"), encryption \(encryption ?? "none"), last own invite \(ownInvite)")
        }
        return facts
    }

    /// The facts of `roomUpgradeTombstonesTheRoomAndMovesItsStateToTheSuccessor` on `server`.
    static func roomUpgradeFacts(on server: some RuleServer) async throws -> [String] {
        let alice = try await server.user("alice")
        let bob = try await server.user("bob")
        let stranger = try await server.user("stranger")
        let room = try await server.createRoom(alice, ["invite": [.string(bob.userId)], "name": "Old", "topic": "t"])
        let roomPath = "rooms/\(RulePath.segment(room))"
        _ = try await server.call(.post, "\(roomPath)/join", body: [:], as: bob)
        func upgrade(_ path: String, _ body: JSONValue, as account: RuleAccount) async throws -> RuleAnswer {
            try await server.call(.post, "\(path)/upgrade", body: body, as: account)
        }
        func state(_ id: String, _ type: String, event: Bool = false) async throws -> JSONValue {
            try await server.call(
                .get, "rooms/\(RulePath.segment(id))/state/\(type)/", query: event ? ["format": "event"] : [:], body: nil, as: alice).json
        }
        func listed(_ levels: JSONValue) -> String {
            levels.field("users")?.field(alice.userId)?.integerValue.map { "\($0)" } ?? "none"
        }
        func tombstoneLevel(_ levels: JSONValue) -> String {
            levels.field("events")?.field("m.room.tombstone")?.integerValue.map { "\($0)" } ?? "none"
        }
        var facts = ["not joined: " + (try await upgrade(roomPath, ["new_version": "12"], as: stranger)).outcome]
        facts.append("without the level: " + (try await upgrade(roomPath, ["new_version": "12"], as: bob)).outcome)
        facts.append("unsupported version: " + (try await upgrade(roomPath, ["new_version": "99"], as: alice)).outcome)
        facts.append("no version: " + (try await upgrade(roomPath, [:], as: alice)).outcome)
        let upgraded = try await upgrade(roomPath, ["new_version": "12"], as: alice)
        let successor = upgraded.json.field("replacement_room")?.textValue ?? ""
        facts.append("upgrade: " + upgraded.outcome)
        let tombstone = try await state(room, "m.room.tombstone", event: true)
        facts.append(
            "tombstone: names the successor \(tombstone.field("content")?.field("replacement_room")?.textValue == successor), "
                + "body \(tombstone.field("content")?.field("body")?.textValue ?? "none"), by the upgrader \(tombstone.field("sender")?.textValue == alice.userId)")
        let locked = try await state(room, "m.room.power_levels")
        facts.append(
            "old room locked: events_default \(locked.field("events_default")?.integerValue ?? -1), invite \(locked.field("invite")?.integerValue ?? -1)")
        let create = try await state(successor, "m.room.create")
        let predecessor = create.field("predecessor")
        facts.append(
            "successor create: version \(create.field("room_version")?.textValue ?? "none"), predecessor is the old room \(predecessor?.field("room_id")?.textValue == room), "
                + "predecessor event \(predecessor?.field("event_id") == nil ? "none" : "present"), creator \(create.field("creator") == nil ? "none" : "present")")
        let whole = try await server.call(.get, "rooms/\(RulePath.segment(successor))/state", as: alice).json.arrayElements ?? []
        facts.append("successor state: " + Set(whole.compactMap { $0.field("type")?.textValue }).sorted().joined(separator: ","))
        let members = whole.filter { $0.field("type")?.textValue == "m.room.member" }.map { event in
            "\(event.field("state_key")?.textValue == alice.userId ? "upgrader" : "someone") \(event.field("content")?.field("membership")?.textValue ?? "?")"
        }
        facts.append("successor members: " + members.joined(separator: ","))
        let levels = try await state(successor, "m.room.power_levels")
        facts.append("successor power levels: tombstone \(tombstoneLevel(levels)), upgrader listed \(listed(levels))")
        facts.append(
            "old member joins the successor: " + (try await server.call(.post, "rooms/\(RulePath.segment(successor))/join", body: [:], as: bob)).outcome)
        let eleven = try await server.createRoom(alice, ["room_version": "11"])
        let fromEleven = try await upgrade("rooms/\(RulePath.segment(eleven))", ["new_version": "12"], as: alice)
        let elevenLevels = try await state(fromEleven.json.field("replacement_room")?.textValue ?? "", "m.room.power_levels")
        facts.append("from version 11: \(fromEleven.outcome), tombstone \(tombstoneLevel(elevenLevels)), upgrader listed \(listed(elevenLevels))")
        let twelve = try await server.createRoom(alice)
        let latest = try await server.call(.get, "rooms/\(RulePath.segment(twelve))/messages", query: ["dir": "b", "limit": "1"], body: nil, as: alice)
        let latestId = latest.json.field("chunk")?.arrayElements?.first?.field("event_id")?.textValue
        let toTen = try await upgrade("rooms/\(RulePath.segment(twelve))", ["new_version": "10"], as: alice)
        let ten = toTen.json.field("replacement_room")?.textValue ?? ""
        let tenCreate = try await state(ten, "m.room.create")
        let tenLevels = try await state(ten, "m.room.power_levels")
        facts.append(
            "to version 10: \(toTen.outcome), names the server \(ten.contains(":")), creator is the upgrader \(tenCreate.field("creator")?.textValue == alice.userId), "
                + "predecessor event is the latest \(tenCreate.field("predecessor")?.field("event_id")?.textValue == latestId), upgrader listed \(listed(tenLevels))")
        return facts
    }

    /// The facts of `createRoomMakesTheRequestedRoomVersion` on `server`.
    static func roomVersionFacts(on server: some RuleServer) async throws -> [String] {
        let alice = try await server.user("alice")
        var facts: [String] = []
        for version in ["7", "11"] {
            let room = try await server.createRoom(alice, ["room_version": .string(version)])
            let path = "rooms/\(RulePath.segment(room))"
            let create = try await server.call(.get, "\(path)/state/m.room.create/", as: alice).json
            let levels = try await server.call(.get, "\(path)/state/m.room.power_levels/", as: alice).json
            facts.append(
                "version \(version): room_version \(create.field("room_version")?.textValue ?? "none"), names the server \(room.contains(":")), "
                    + "creator named \(create.field("creator")?.textValue == alice.userId), "
                    + "creator listed \(levels.field("users")?.field(alice.userId)?.integerValue.map { "\($0)" } ?? "none"), "
                    + "tombstone \(levels.field("events")?.field("m.room.tombstone")?.integerValue.map { "\($0)" } ?? "none")")
        }
        facts.append("version 99: " + (try await server.call(.post, "createRoom", body: ["room_version": "99"], as: alice)).outcome)
        return facts
    }
}

/// One invitee of `inviteTimeFacts`: what its fact is called, its account and the position its `/sync` reads from.
struct InviteeCase {
    /// The fact's label.
    let label: String
    /// The invitee.
    let account: RuleAccount
    /// The `next_batch` of the invitee's sync before the invite.
    let since: String
}
