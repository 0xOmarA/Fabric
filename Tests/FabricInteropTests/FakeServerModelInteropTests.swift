import CryptoKit
import FabricAPI
import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestServer
import Foundation
import Testing

/// Every rule `ServerModel` (FabricTestServer's stateful routes) follows, checked once against tuwunel in plain HTTP
/// (docs/TESTING.md 2, "Servers"; run-17 F-PEER): each test runs one scenario on the model and on a `ServerFarm`
/// tenant and expects the same facts from both, written out, so a model that drifts from tuwunel, or a tuwunel that
/// changes, fails here and nowhere else. `InProcessPeer` is checked the same way: two peers exchange keys and messages,
/// verify each other by SAS and share a held room key through tuwunel with the outcome they get from the model.
///
/// Facts never hold IDs or tokens, only what the rule decides: statuses, error codes, equalities and labels.
struct FakeServerModelInteropTests {
    /// The same transaction ID from the same device answers the event it made; another device of the same user makes a
    /// new event; both devices of the user see the transaction IDs.
    @Test func sendIsIdempotentPerDevice() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: false)

        // Act
        let model = try await Self.sendFacts(on: ModelRuleServer())
        let real = try await Self.sendFacts(on: tuwunel)

        // Assert
        let expected = [
            "first send: 200", "same device again answers the same event: true", "other device makes a new event: true",
            "messages in the room: 2", "transaction IDs the other device sees: t1,t1",
        ]
        #expect(model == expected)
        #expect(real == expected)
    }

    /// A room's creation writes the same state for each preset: version 12, `invite` and `can_join` guest access for
    /// private rooms and the default, `public` and no guest access for `public_chat`, shared history; a name, a topic
    /// (also as the plain-text block of `m.topic`) and `initial_state` entries become state.
    @Test func roomCreationWritesThePresetsState() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: false)

        // Act
        let model = try await Self.creationFacts(on: ModelRuleServer())
        let real = try await Self.creationFacts(on: tuwunel)

        // Assert
        let privateState =
            "m.room.create,m.room.guest_access,m.room.history_visibility,m.room.join_rules,m.room.member,m.room.power_levels"
        let expected = [
            "default: version 12, \(privateState), invite, can_join, shared",
            "private_chat: version 12, \(privateState), invite, can_join, shared",
            "public_chat: version 12, m.room.create,m.room.history_visibility,m.room.join_rules,m.room.member,m.room.power_levels, public, none, shared",
            #"named: m.room.name n, m.room.topic {"m.topic":{"m.text":[{"body":"t"}]},"topic":"t"}, org.fabric.rule {"v":1}"#,
        ]
        #expect(model == expected)
        #expect(real == expected)
    }

    /// Membership: a non-member's send and an uninvited join of an invite-only room are refused, a public room is
    /// joined, an invite shows the invitee the room's stripped state (also the avatar, canonical alias, encryption,
    /// name and topic of a room that has them), a joined user cannot be invited, a user who is not joined cannot
    /// invite, a pending invite is in the first `/sync` after it only, joining again changes nothing, joins and leaves
    /// move the room between the sync sections with the user's own membership event, a left room is in the first
    /// `/sync` after the leave only, and a rejected invite moves its room from the invite section to the leave section
    /// with the invitee's own leave.
    @Test func membershipFollowsTheJoinRulesAndMovesBetweenSyncSections() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: false)

        // Act
        let model = try await Self.membershipFacts(on: ModelRuleServer())
        let real = try await Self.membershipFacts(on: tuwunel)

        // Assert
        let expected = [
            "non-member send: 403 M_FORBIDDEN", "join without invite: 403 M_FORBIDDEN", "join public room: 200",
            "invite: 200", "invite state: m.room.create -,m.room.join_rules -,m.room.member invitee,m.room.member inviter",
            "invite state of a described room: m.room.avatar -,m.room.canonical_alias -,m.room.create -,m.room.encryption -,"
                + "m.room.join_rules -,m.room.member invitee,m.room.member inviter,m.room.name -,m.room.topic -",
            "invite a joined user: 403 M_FORBIDDEN", "invite by a non-member: 403 M_FORBIDDEN",
            "next sync while invited: invites listed again false", "join: 200", "join again: 200",
            "after join: joined true, invited false, own joins 1",
            "leave: 200", "after leave: left true, last event own leave", "next sync after the leave: listed again false",
            "reject: 200", "after reject: left true, invited false, last event own leave",
        ]
        #expect(model == expected)
        #expect(real == expected)
    }

    /// A room created with `is_direct: true` writes the invitee's `m.room.member` invite with `is_direct: true`, which is
    /// how the invited client learns the room is a direct chat (CS API `POST /createRoom`); a room created without it, and
    /// an invite sent later through `/invite` (as tuwunel's room upgrade leaves a successor's invites, EI T6), write the
    /// invite without the key. The inviter's state read and the invitee's stripped invite state agree.
    @Test func aDirectChatsInviteCarriesIsDirectAndAnotherRoomsInviteDoesNot() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: false)

        // Act
        let model = try await Self.directInviteFacts(on: ModelRuleServer())
        let real = try await Self.directInviteFacts(on: tuwunel)

        // Assert
        let expected = [
            "direct: inviter reads invite with is_direct true, invitee's invite state is_direct true",
            "not direct: inviter reads invite with is_direct none, invitee's invite state is_direct none",
            "invited later: inviter reads invite with is_direct none, invitee's invite state is_direct none",
        ]
        #expect(model == expected)
        #expect(real == expected)
    }

    /// A joined room's `summary` gives its joined and invited member counts in an initial `/sync` and whenever they
    /// changed since `since`: after a member joined, after an invite, and after a member joined in a gap the capped
    /// timeline does not show. (tuwunel also sends `m.heroes`, and decides on other sections by what its earlier answers
    /// held; the facts leave both out, as the model does.)
    @Test func summaryCountsFollowEveryChangeOfTheMemberCounts() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: false)

        // Act
        let model = try await Self.summaryFacts(on: ModelRuleServer())
        let real = try await Self.summaryFacts(on: tuwunel)

        // Assert
        let expected = [
            "initial: joined 1, invited 1", "after a join: joined 2, invited 0", "after an invite: joined 2, invited 1",
            "after a join in a gap: joined 3, invited 0, limited true",
        ]
        #expect(model == expected)
        #expect(real == expected)
    }

    /// The facts of `summaryCountsFollowEveryChangeOfTheMemberCounts` on `server`.
    static func summaryFacts(on server: some RuleServer) async throws -> [String] {
        let alice = try await server.user("alice")
        let bob = try await server.user("bob")
        let carol = try await server.user("carol")
        let room = try await server.createRoom(alice, ["invite": [.string(bob.userId)]])
        let roomPath = "rooms/\(RulePath.segment(room))"
        func summary(_ answer: RuleAnswer) -> String {
            guard let counts = answer.json.field("rooms")?.field("join")?.field(room)?.field("summary") else {
                return "no summary"
            }
            let joined = counts.field("m.joined_member_count")?.integerValue.map { "\($0)" } ?? "-"
            let invited = counts.field("m.invited_member_count")?.integerValue.map { "\($0)" } ?? "-"
            return "joined \(joined), invited \(invited)"
        }
        let first = try await server.sync(alice, since: nil)
        var facts = ["initial: " + summary(first)]
        _ = try await server.call(.post, "\(roomPath)/join", body: [:], as: bob)
        let afterJoin = try await server.sync(alice, since: first.json.field("next_batch")?.textValue)
        facts.append("after a join: " + summary(afterJoin))
        _ = try await server.call(.post, "\(roomPath)/invite", body: ["user_id": .string(carol.userId)], as: alice)
        let afterInvite = try await server.sync(alice, since: afterJoin.json.field("next_batch")?.textValue)
        facts.append("after an invite: " + summary(afterInvite))
        _ = try await server.call(.post, "\(roomPath)/join", body: [:], as: carol)
        for index in 0..<12 {
            _ = try await server.call(.put, "\(roomPath)/send/m.room.message/gap\(index)", body: ["msgtype": "m.text", "body": "gap"], as: bob)
        }
        let afterGap = try await server.sync(alice, since: afterInvite.json.field("next_batch")?.textValue)
        let limited = afterGap.json.field("rooms")?.field("join")?.field(room)?.field("timeline")?.field("limited") == .bool(true)
        facts.append("after a join in a gap: " + summary(afterGap) + ", limited \(limited)")
        server.endHeldRequests()
        return facts
    }

    /// A kick: a non-member's kick is refused, a joined user's kick by a member makes the target leave, a kick repeated
    /// after the target left (a retry after a lost response) is refused with `M_FORBIDDEN` like a real refusal, `GET
    /// /joined_rooms` lists a room for its joined members only, the kicked user no longer, `GET /members` gives the
    /// members' current member events, each naming the room, to a member and refuses a non-member, and a state read with
    /// `format=event` gives the whole member event the kick wrote, with its room.
    @Test func kickMakesTheTargetLeaveARepeatIsRefusedAndJoinedRoomsFollow() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: false)

        // Act
        let model = try await Self.kickFacts(on: ModelRuleServer())
        let real = try await Self.kickFacts(on: tuwunel)

        // Assert
        let expected = [
            "joined rooms of the joined member: true", "members: kicker join,target join", "members for a non-member: 403 M_FORBIDDEN",
            "kick by a non-member: 403 M_FORBIDDEN", "kick: 200", "membership after the kick: leave", "repeated kick: 403 M_FORBIDDEN",
            "members after the kick: kicker join,target leave",
            "member event with format=event: type m.room.member, state key is the target true, sender is the kicker true, event ID true, room ID true, membership leave",
            "joined rooms of the kicked user: false", "joined rooms of the kicker: true",
        ]
        #expect(model == expected)
        #expect(real == expected)
    }

    /// The facts of `kickMakesTheTargetLeaveARepeatIsRefusedAndJoinedRoomsFollow` on `server`.
    static func kickFacts(on server: some RuleServer) async throws -> [String] {
        let alice = try await server.user("alice")
        let bob = try await server.user("bob")
        let carol = try await server.user("carol")
        let room = try await server.createRoom(alice, ["invite": [.string(bob.userId)]])
        let roomPath = "rooms/\(RulePath.segment(room))"
        _ = try await server.call(.post, "\(roomPath)/join", body: [:], as: bob)
        func lists(_ account: RuleAccount) async throws -> Bool {
            guard case .array(let rooms)? = try await server.call(.get, "joined_rooms", as: account).json.field("joined_rooms") else {
                return false
            }
            return rooms.contains(.string(room))
        }
        func members(as account: RuleAccount) async throws -> String {
            let answer = try await server.call(.get, "\(roomPath)/members", as: account)
            guard case .array(let chunk)? = answer.json.field("chunk") else {
                return answer.outcome
            }
            let labels = chunk.map { event -> String in
                let key = event.field("state_key")?.textValue
                let who = key == alice.userId ? "kicker" : key == bob.userId ? "target" : "other"
                return "\(who) \(event.field("content")?.field("membership")?.textValue ?? "?")\(event.field("room_id")?.textValue == room ? "" : " outside the room")"
            }
            return labels.sorted().joined(separator: ",")
        }
        let kick: JSONValue = ["user_id": .string(bob.userId)]
        var facts = ["joined rooms of the joined member: \(try await lists(bob))"]
        facts.append("members: " + (try await members(as: alice)))
        facts.append("members for a non-member: " + (try await members(as: carol)))
        facts.append("kick by a non-member: " + (try await server.call(.post, "\(roomPath)/kick", body: kick, as: carol)).outcome)
        facts.append("kick: " + (try await server.call(.post, "\(roomPath)/kick", body: kick, as: alice)).outcome)
        let member = try await server.call(.get, "\(roomPath)/state/m.room.member/\(RulePath.segment(bob.userId))", as: alice)
        facts.append("membership after the kick: " + (member.json.field("membership")?.textValue ?? member.outcome))
        facts.append("repeated kick: " + (try await server.call(.post, "\(roomPath)/kick", body: kick, as: alice)).outcome)
        facts.append("members after the kick: " + (try await members(as: alice)))
        let event = try await server.call(.get, "\(roomPath)/state/m.room.member/\(RulePath.segment(bob.userId))", query: ["format": "event"], body: nil, as: alice)
        facts.append(
            "member event with format=event: type \(event.json.field("type")?.textValue ?? "-"), state key is the target "
                + "\(event.json.field("state_key")?.textValue == bob.userId), sender is the kicker \(event.json.field("sender")?.textValue == alice.userId), "
                + "event ID \(event.json.field("event_id")?.textValue != nil), room ID \(event.json.field("room_id")?.textValue == room), membership \(event.json.field("content")?.field("membership")?.textValue ?? "-")")
        facts.append("joined rooms of the kicked user: \(try await lists(bob))")
        facts.append("joined rooms of the kicker: \(try await lists(alice))")
        return facts
    }

    /// Joining a room the server does not hold, by room ID or through `/join`, with an ID naming the server itself or
    /// a room-version-12 ID naming none, is 500 `M_UNKNOWN`: the server has no other server to join through.
    @Test func joiningAnUnknownRoomFindsNoServerToJoinThrough() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: false)

        // Act
        let model = try await Self.unknownRoomFacts(on: ModelRuleServer())
        let real = try await Self.unknownRoomFacts(on: tuwunel)

        // Assert
        let expected = [
            "rooms/{id}/join, own server: 500 M_UNKNOWN", "rooms/{id}/join, version 12: 500 M_UNKNOWN",
            "join/{id}, own server: 500 M_UNKNOWN", "join/{id}, version 12: 500 M_UNKNOWN",
        ]
        #expect(model == expected)
        #expect(real == expected)
    }

    /// A send, an invite, a state write and state reads naming a room the server does not hold, by an ID naming the
    /// server itself or a room-version-12 ID naming none: a send or a state write is 500 `M_UNKNOWN` (the server cannot
    /// build an event for the room), an invite 403 `M_FORBIDDEN` (the inviter is not joined), a read of a piece of
    /// state 404 `M_NOT_FOUND` and of the whole state 403 `M_FORBIDDEN` (the reader may not see the room's state).
    @Test func unknownRoomSendAndStateWriteFailWhileInvitesAndReadsAreRefused() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: false)

        // Act
        let model = try await Self.unknownRoomRequestFacts(on: ModelRuleServer())
        let real = try await Self.unknownRoomRequestFacts(on: tuwunel)

        // Assert
        let expected = ["own server", "version 12"].flatMap { label in
            [
                "send, \(label): 500 M_UNKNOWN", "invite, \(label): 403 M_FORBIDDEN", "state write, \(label): 500 M_UNKNOWN",
                "state read, \(label): 404 M_NOT_FOUND", "whole state read, \(label): 403 M_FORBIDDEN",
            ]
        }
        #expect(model == expected)
        #expect(real == expected)
    }

    /// A leave is answered 200 whatever the caller's membership: by a user with no membership in the room, of a room
    /// the server does not hold, and a second time after a leave. None of them writes a leave event, yet each marks
    /// the room left, so the leaver's next incremental `/sync` lists it under `rooms.leave` and a later one does not.
    /// Each section has no timeline events: a held room's gives in `state` the room's state at the leave, or only the
    /// topic Alice set after it in the room that changed later; the section of the room the server does not hold
    /// gives a stand-in leave of the leaver.
    @Test func leaveWithoutAMembershipIsAnsweredAndListsTheRoomOnce() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: false)

        // Act
        let model = try await Self.leaveFacts(on: ModelRuleServer())
        let real = try await Self.leaveFacts(on: tuwunel)

        // Assert
        let privateState = [
            "m.room.create", "m.room.guest_access", "m.room.history_visibility", "m.room.join_rules", "m.room.member Alice join",
        ]
        let expected = [
            "first leave: 200", "leave without a membership: 200", "leave without a membership of the room changed later: 200",
            "leave of a room the server does not hold: 200", "second leave: 200", "topic after the leave: 200",
            "next sync lists under leave: room without a membership true, room not held true, room left twice true",
            "room without a membership: timeline events 0, state " + (privateState + ["m.room.power_levels"]).joined(separator: ","),
            "room changed after the leave: timeline events 0, state m.room.topic",
            "room not held: timeline events 0, state m.room.member Carol leave",
            "room left twice: timeline events 0, state "
                + (privateState + ["m.room.member Bob leave", "m.room.power_levels"]).joined(separator: ","),
            "membership events the leaves wrote: 0", "later sync lists under leave: none",
        ]
        #expect(model == expected)
        #expect(real == expected)
    }

    /// A to-device message goes into the recipient's next `/sync` once per transaction ID, comes again for the same
    /// `since`, not after a later one, and `*` reaches every device of the user.
    @Test func toDeviceMessagesReachTheNextSyncOncePerTransaction() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: false)

        // Act
        let model = try await Self.toDeviceFacts(on: ModelRuleServer())
        let real = try await Self.toDeviceFacts(on: tuwunel)

        // Assert
        let expected = [
            "sends: 200,200", #"first sync: m.test from sender {"n":1}"#, #"same since again: m.test from sender {"n":1}"#,
            "later since: none", #"every device: m.test from sender {"all":true}"#,
        ]
        #expect(model == expected)
        #expect(real == expected)
    }

    /// Keys: uploads count one-time keys per algorithm and ignore an ID uploaded again; a query answers the uploaded
    /// device keys (besides the `unsigned` a server may add, such as tuwunel's device display name), only those of the
    /// devices it names, and those of every device when it names none; claims hand out
    /// one-time keys in key-ID order, then the fallback key, which stays and is marked used; an unknown device gets
    /// nothing.
    @Test func keysAreCountedClaimedInKeyOrderThenFromTheFallback() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: false)

        // Act
        let model = try await Self.keyFacts(on: ModelRuleServer())
        let real = try await Self.keyFacts(on: tuwunel)

        // Assert
        let expected = [
            "uploads: 3,3,3", "sync: 3 left, unused fallback signed_curve25519", "query answers the uploaded keys: true",
            "query naming the first device: first", "query naming none: first,second",
            "claim: signed_curve25519:K0, 2 left, unused fallback signed_curve25519",
            "claim: signed_curve25519:K1, 1 left, unused fallback signed_curve25519",
            "claim: signed_curve25519:K2, 0 left, unused fallback signed_curve25519",
            "claim: signed_curve25519:F1 fallback, 0 left, unused fallback none",
            "claim: signed_curve25519:F1 fallback, 0 left, unused fallback none", "unknown device: nothing",
        ]
        #expect(model == expected)
        #expect(real == expected)
    }

    /// Cross-signing: a user's first upload of master, self-signing and user-signing keys needs no user-interactive
    /// authentication and is a device-list change of the user; a query answers the master and self-signing keys as
    /// uploaded to anyone, the user-signing key to the user only; the same keys again need none either, another master
    /// key asks for the password stage; a self-signing signature of a device is answered with no failures, is a
    /// device-list change, and the device's keys then carry it; another master with its self-signing and user-signing
    /// keys, sent with the password stage as a client's bootstrap (and `InProcessPeer.publishCrossSigning`) sends it,
    /// replaces the identity, and a query answers the new keys.
    @Test func crossSigningKeysArePublishedOnceAndSignaturesReachTheDeviceKeys() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: false)

        // Act
        let model = try await Self.crossSigningFacts(on: ModelRuleServer())
        let real = try await Self.crossSigningFacts(on: tuwunel)

        // Assert
        let expected = [
            "first upload: 200", "upload changes bob's device list: true",
            "alice's query: master true, self-signing true, user-signing absent", "bob's query: master true, self-signing true, user-signing true",
            "same keys again: 200", "another master: 401 m.login.password session true", "signature upload: 200, failures none",
            "signature changes bob's device list: true", "device keys carry: self-signing true, own true",
            "another master with the password stage: 200", "alice's query after it: master true, self-signing true",
        ]
        #expect(model == expected)
        #expect(real == expected)
    }

    /// A key upload is a device-list change for the uploader, also one in no room, and for the users who share a room
    /// with the uploader, and for no one else: in an incremental `/sync` from before the upload and in an initial
    /// `/sync` after it alike.
    @Test func keyUploadChangesTheDeviceListOfTheUploaderAndRoomMatesOnly() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: false)

        // Act
        let model = try await Self.deviceListFacts(on: ModelRuleServer())
        let real = try await Self.deviceListFacts(on: tuwunel)

        // Assert
        let expected = [
            "alice sees: alice,bob", "carol sees: carol", "alice's initial sync: alice,bob", "bob's initial sync: alice,bob",
            "carol's initial sync: carol",
        ]
        #expect(model == expected)
        #expect(real == expected)
    }

    /// Account data is the caller's own: missing token 401, a type never written 404, another user's 403 both ways;
    /// a write is read back and reaches the next `/sync` once; room account data likewise, in the room's section, and
    /// may be written for a room the user is not in.
    @Test func accountDataIsTheCallersOwnAndReachesTheNextSyncOnce() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: false)

        // Act
        let model = try await Self.accountDataFacts(on: ModelRuleServer())
        let real = try await Self.accountDataFacts(on: tuwunel)

        // Assert
        let expected = [
            "no token: 401 M_MISSING_TOKEN", "never written: 404 M_NOT_FOUND", "write: 200", #"read: {"v":1}"#,
            "other user writes: 403 M_FORBIDDEN", "other user reads: 403 M_FORBIDDEN", "next sync: m.x", "sync after: none",
            "room write: 200", #"room read: {"w":1}"#, "room sync: m.y", "room write elsewhere: 200",
        ]
        #expect(model == expected)
        #expect(real == expected)
    }

    /// `/messages` pages back from the `prev_batch` of a capped window: newest first, the message before the window
    /// first, each page that holds an event with an `end` the next begins from (the one that reaches the room's
    /// creation too), and the page past the creation empty and without one; forwards from a `since`, oldest first; a
    /// user who never joined is refused.
    @Test func messagesPageBackFromAPrevBatchToTheRoomsCreation() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: false)

        // Act
        let model = try await Self.historyFacts(on: ModelRuleServer())
        let real = try await Self.historyFacts(on: tuwunel)

        // Assert
        let expected = [
            "window: 10 events, limited true", "page back: h5,h4,h3, end true", "next page: h2,h1,a membership, end true",
            "to the start: last m.room.create, end true",
            "past the start: 0 events, end false", "forwards: h1,h2", "stranger: 403 M_FORBIDDEN",
        ]
        #expect(model == expected)
        #expect(real == expected)
    }

    /// A read receipt from the user's other device reaches the next `/sync` of every member as the room's `m.receipt`,
    /// a newer one of the same type replacing it, and a private one reaches the user's own devices only; a threaded
    /// receipt (body `thread_id`) is kept apart from the unthreaded one and from another thread's, a later one in its
    /// thread replacing only that thread's, and the `m.receipt` content carries its `thread_id`; a receipt of an event
    /// the server does not hold is answered too, and so is one from a user who is not joined.
    @Test func readReceiptsReachEveryMembersNextSyncAndPrivateOnesTheUsersOwn() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: false)

        // Act
        let model = try await Self.receiptFacts(on: ModelRuleServer())
        let real = try await Self.receiptFacts(on: tuwunel)

        // Assert
        let expected = [
            "read: 200", "alice sees: r2 m.read bob", "read again: 200", "bob sees: r3 m.read bob", "private: 200",
            "bob sees private: r3 m.read.private bob", "alice sees private: none", "threaded t1: 200", "threaded t2: 200",
            "threaded t3: 200", "alice's initial sync sees: r3 m.read bob,t2 m.read bob thread r2,t3 m.read bob thread r1", "unknown event: 200",
            "not joined: 200",
        ]
        #expect(model == expected)
        #expect(real == expected)
    }

    /// An inline filter's `room.rooms` limits a `/sync`'s joined rooms to the listed ones, as a bootstrap chunk asks.
    @Test func inlineRoomFilterLimitsTheSyncToItsRooms() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: false)

        // Act
        let model = try await Self.roomFilterFacts(on: ModelRuleServer())
        let real = try await Self.roomFilterFacts(on: tuwunel)

        // Assert
        let expected = ["unfiltered: first,second", "filtered: second"]
        #expect(model == expected)
        #expect(real == expected)
    }

    /// Registration: a challenge with one `m.login.registration_token` stage and a session; a wrong token for that
    /// session is asked again with `M_FORBIDDEN`; a session the server never opened is refused 403; a taken username is
    /// refused 400 `M_USER_IN_USE` before any stage; tokens unknown or missing are 401 with their codes.
    @Test func registrationStagesAndTokenRefusalsMatch() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: false)

        // Act
        let model = try await Self.registrationFacts(on: ModelRuleServer())
        let real = try await Self.registrationFacts(on: tuwunel)

        // Assert
        let expected = [
            "challenge: 401, stages m.login.registration_token, session true",
            "wrong token: 401 M_FORBIDDEN, stages m.login.registration_token", "unknown session: 403 M_FORBIDDEN",
            "taken username: 400 M_USER_IN_USE", "unknown token: 401 M_UNKNOWN_TOKEN", "no token: 401 M_MISSING_TOKEN",
            "whoami: device_id,user_id",
        ]
        #expect(model == expected)
        #expect(real == expected)
    }

    /// Guests: a guest registers and says so in `whoami`; it may join an invite-only room with `can_join` guest access
    /// it was invited to, and not a public room without guest access, nor, though invited, a room whose guest access
    /// is `forbidden` or a public room without guest access.
    @Test func guestsRegisterAndJoinOnlyRoomsThatAdmitGuests() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: true)

        // Act
        let model = try await Self.guestFacts(on: ModelRuleServer())
        let real = try await Self.guestFacts(on: tuwunel)

        // Assert
        let expected = [
            "register: access_token,device_id,user_id", "whoami: device_id,is_guest,user_id",
            "join public room: 403 M_FORBIDDEN", "join invited room: 200",
            "join invited room without guest access: 403 M_FORBIDDEN", "join invited public room: 403 M_FORBIDDEN",
        ]
        #expect(model == expected)
        #expect(real == expected)
    }

    /// Guest registration on a server that does not allow it is refused.
    @Test func guestRegistrationIsRefusedWhenNotAllowed() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: false)

        // Act
        let model = try await ModelRuleServer(guests: .disabled).call(
            .post, "register", query: ["kind": "guest"], body: [:], as: nil)
        let real = try await tuwunel.call(.post, "register", query: ["kind": "guest"], body: [:], as: nil)

        // Assert
        #expect(model.outcome == "403 M_GUEST_ACCESS_FORBIDDEN")
        #expect(real.outcome == "403 M_GUEST_ACCESS_FORBIDDEN")
    }

    /// The default upgrade is tuwunel's (EI T7): `guest_access_token` is ignored, so the guest's own localpart is
    /// refused 400 `M_USER_IN_USE` before any stage, and another username registers that separate user through the
    /// normal stage while the guest stays a guest.
    @Test func guestUpgradeIgnoresTheGuestTokenAsTuwunelDoes() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: true)

        // Act
        let model = try await Self.upgradeFacts(on: ModelRuleServer())
        let real = try await Self.upgradeFacts(on: tuwunel)

        // Assert
        let expected = [
            "own localpart: 400 M_USER_IN_USE", "other username: 401, stages m.login.registration_token",
            "after the stage: 200, the named user true", "guest after: is_guest true",
        ]
        #expect(model == expected)
        #expect(real == expected)
    }

    /// The emulated in-place upgrade that keeps the old token rests on what tuwunel does when the operator gives a
    /// guest a password (EI T8): the guest's token keeps answering as the same user and device.
    @Test func guestMadeFullKeepsItsTokenUserAndDevice() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: true)

        // Act
        let model = try await Self.keptTokenFacts(on: ModelRuleServer())
        let real = try await Self.keptTokenFacts(on: tuwunel)

        // Assert
        let expected = ["old token: 200", "same user: true", "same device: true"]
        #expect(model == expected)
        #expect(real == expected)
    }

    /// A room event in another member's incremental `/sync` carries content, ID, timestamp, sender and type, and no
    /// transaction ID.
    @Test func timelineEventsCarryTheSameMembers() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: false)

        // Act
        let model = try await Self.eventFacts(on: ModelRuleServer())
        let real = try await Self.eventFacts(on: tuwunel)

        // Assert
        let expected = ["members: content,event_id,origin_server_ts,sender,type", "transaction ID for another user: false"]
        #expect(model == expected)
        #expect(real == expected)
    }

    /// State: a joined member writes state under a type and a state key and reads back the latest content; a type
    /// never written, or written only under another key, is 404 `M_NOT_FOUND`; an invited user who has not joined may
    /// not write it (403 `M_FORBIDDEN`), and reading it is 404 `M_NOT_FOUND` for the invitee and a stranger alike,
    /// while a stranger's read of the whole state is 403 `M_FORBIDDEN`; a former member of the room, whose history
    /// visibility is the default `shared`, reads its current state, a piece of it and the whole.
    @Test func stateIsWrittenByJoinedMembersAndNotFoundForOthers() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: false)

        // Act
        let model = try await Self.stateFacts(on: ModelRuleServer())
        let real = try await Self.stateFacts(on: tuwunel)

        // Assert
        let expected = [
            "write: 200,200", #"read: {"topic":"second"}"#, "keyed write: 200", #"keyed read: {"v":1}"#,
            "other key: 404 M_NOT_FOUND", "never written: 404 M_NOT_FOUND", "invitee write: 403 M_FORBIDDEN",
            "invitee read: 404 M_NOT_FOUND", "stranger read: 404 M_NOT_FOUND", "stranger reads the whole state: 403 M_FORBIDDEN",
            "former member leaves: 200,200", #"former member read: {"topic":"second"}"#, "former member reads the whole state: 200",
        ]
        #expect(model == expected)
        #expect(real == expected)
    }

    /// Who besides a member reads a room's state follows its history visibility: in a `world_readable` room a stranger
    /// reads a piece of state and the whole state; in an `invited` room the invitee reads both and a stranger gets 404
    /// `M_NOT_FOUND` for the piece and 403 `M_FORBIDDEN` for the whole; in a `joined` room a former member gets 404 and
    /// 403 too.
    @Test func historyVisibilityDecidesWhoBesidesMembersReadsState() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: false)

        // Act
        let model = try await Self.visibilityFacts(on: ModelRuleServer())
        let real = try await Self.visibilityFacts(on: tuwunel)

        // Assert
        let expected = [
            "history visibility writes: 200,200,200",
            "world_readable, stranger: piece topic t, whole 200", "invited, invitee: piece topic t, whole 200",
            "invited, stranger: piece 404 M_NOT_FOUND, whole 403 M_FORBIDDEN",
            "joined, former member leaves: 200,200",
            "joined, former member: piece 404 M_NOT_FOUND, whole 403 M_FORBIDDEN",
        ]
        #expect(model == expected)
        #expect(real == expected)
    }

    /// A left room's window ends at the leave and holds at most its last ten events: nine messages and the leave come
    /// whole, not `limited` and without state; a topic change, twelve messages and the leave give only the last ten,
    /// from the fourth message to the leave, `limited`, with the topic the skipped events changed. A rejected invite's
    /// window holds the message sent while Bob was only invited, and his leave, without state. A room made after
    /// `since` that Bob joined gives the last ten events up to his leave, `limited`, with the room's whole state from
    /// before them, as nothing of it stood at `since`. All carry a `prev_batch`.
    @Test func leaveWindowIsTheLastTenEventsUpToTheLeave() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: false)

        // Act
        let model = try await Self.leaveWindowFacts(on: ModelRuleServer())
        let real = try await Self.leaveWindowFacts(on: tuwunel)

        // Assert
        let expected = [
            "nine messages and the leave: 10 events, limited false, first x1, last Bob's leave, prev_batch true; state none",
            "a topic, twelve messages and the leave: 10 events, limited true, first w4, last Bob's leave, prev_batch true; "
                + "state m.room.topic",
            "a message while invited and the rejection: 2 events, limited false, first r1, last Bob's leave, prev_batch true; "
                + "state none",
            "a room made since, Bob's join, twelve messages and the leave: 10 events, limited true, first v4, last Bob's leave, "
                + "prev_batch true; state m.room.create,m.room.guest_access,m.room.history_visibility,m.room.join_rules,"
                + "m.room.member Alice,m.room.member Bob,m.room.power_levels",
        ]
        #expect(model == expected)
        #expect(real == expected)
    }

    /// The timeline window: an initial `/sync` gives a room's last ten events, `limited`, with the state from before
    /// them; an incremental `/sync` gives a room joined since then only the events after `since` (the join), still
    /// `limited` and with the state before them; a room joined before gives its new events, not `limited`, without
    /// state, while they are ten or fewer, and with thirteen new events only the last ten, `limited`, with the state
    /// the three skipped events changed.
    @Test func syncWindowIsTheLastTenEventsInitiallyAndTheLastTenSinceAfterwards() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: false)

        // Act
        let model = try await Self.windowFacts(on: ModelRuleServer())
        let real = try await Self.windowFacts(on: tuwunel)

        // Assert
        let state =
            "m.room.create,m.room.guest_access,m.room.history_visibility,m.room.join_rules,m.room.member Alice,"
            + "m.room.member Bob,m.room.power_levels"
        let expected = [
            "initial: 10 events, limited true, first w3, last w12; state \(state)",
            "joined since: 1 events, limited true, first Bob's join, last Bob's join; state \(state)",
            "joined before: 2 events, limited false, first Bob's join, last w13; state ",
            "thirteen since: 10 events, limited true, first w16, last w25; state m.room.topic",
        ]
        #expect(model == expected)
        #expect(real == expected)
    }

    /// A long poll from before a send is answered with the send's event: on the model by the send itself, the poll
    /// parked before the send and the server ended right after it, so a send that does not answer the poll fails the
    /// check; on tuwunel when the event is written (well before the poll's timeout), or at once when the poll arrives
    /// after the send, which the test cannot order on a real server.
    @Test func longPollFromBeforeASendIsAnsweredWithItsEvent() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: false)

        // Act
        let model = try await Self.longPollFacts(on: ModelRuleServer())
        let real = try await Self.longPollFacts(on: tuwunel)

        // Assert
        #expect(model == ["poll answered with the event: true"])
        #expect(real == ["poll answered with the event: true"])
    }

    /// Two in-process peers exchange ten messages across one rotation through tuwunel with the counts they get through
    /// the model: every message decrypted, two room keys over one Olm session on one claimed one-time key.
    @Test func inProcessPeersGetTheSameCountsThroughTuwunel() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: false)

        // Act
        let model = try await Self.peerFacts(on: ModelRuleServer())
        let real = try await Self.peerFacts(on: tuwunel)

        // Assert
        let expected = [
            "bodies: m1,m2,m3,m4,m5,m6,m7,m8,m9,m10",
            "receiver: decrypted 10, failures 0, room keys 2, olm sessions 1, waiting 0",
            "sender: megolm sessions 2, room keys sent 2, olm sessions 1, one-time keys claimed 1, rejected devices 0",
        ]
        #expect(model == expected)
        #expect(real == expected)
    }

    /// Two in-process peers verify each other by SAS over to-device and one holds a room key back, through tuwunel with
    /// the outcome they get through the model: both flows end verified with the other's device key and the same codes,
    /// each peer sent and handled five verification messages, and the two held messages wait until the held key is
    /// shared, then decrypt.
    @Test func inProcessPeersVerifyBySasAndShareAHeldKeyAsThroughTuwunel() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: false)

        // Act
        let model = try await Self.peerSasFacts(on: ModelRuleServer())
        let real = try await Self.peerSasFacts(on: tuwunel)

        // Assert
        let expected = [
            "alice verified bob's device key: true", "bob verified alice's device key: true", "codes match: true",
            "verification messages: sent 5 and 5, handled 5 and 5, ignored 0 and 0",
            "held: decrypted 0 and waiting 2 before the share, 1 payload shared, decrypted 2 and waiting 0 after it",
        ]
        #expect(model == expected)
        #expect(real == expected)
    }

    // MARK: Scenarios

    /// Sends one transaction twice from one device and once from another.
    static func sendFacts(on server: some RuleServer) async throws -> [String] {
        let alice = try await server.user("alice")
        let other = try await server.login(alice)
        let room = try await server.createRoom(alice)
        let path = "rooms/\(RulePath.segment(room))/send/m.room.message/t1"
        let first = try await server.call(.put, path, body: ["msgtype": "m.text", "body": "one"], as: alice)
        let again = try await server.call(.put, path, body: ["msgtype": "m.text", "body": "two"], as: alice)
        let elsewhere = try await server.call(.put, path, body: ["msgtype": "m.text", "body": "three"], as: other)
        let sync = try await server.sync(other, since: nil)
        let messages = Self.timeline(sync, room: room, section: "join").filter { $0.field("type")?.textValue == "m.room.message" }
        let eventId = { (answer: RuleAnswer) in answer.json.field("event_id")?.textValue }
        return [
            "first send: \(first.status)", "same device again answers the same event: \(eventId(first) == eventId(again))",
            "other device makes a new event: \(eventId(elsewhere) != eventId(first))", "messages in the room: \(messages.count)",
            "transaction IDs the other device sees: "
                + messages.compactMap { $0.field("unsigned")?.field("transaction_id")?.textValue }.joined(separator: ","),
        ]
    }

    /// Creates a room with each preset and reads its state.
    static func creationFacts(on server: some RuleServer) async throws -> [String] {
        let alice = try await server.user("alice")
        var facts: [String] = []
        for preset in ["default", "private_chat", "public_chat"] {
            let body: JSONValue = preset == "default" ? [:] : ["preset": .string(preset)]
            let room = try await server.createRoom(alice, body)
            let state = try await server.call(.get, "rooms/\(RulePath.segment(room))/state", as: alice).json.arrayElements ?? []
            func content(_ type: String, _ key: String) -> String {
                state.first { $0.field("type")?.textValue == type }?.field("content")?.field(key)?.textValue ?? "none"
            }
            let types = Set(state.compactMap { $0.field("type")?.textValue }).sorted().joined(separator: ",")
            facts.append(
                "\(preset): version \(content("m.room.create", "room_version")), \(types), "
                    + "\(content("m.room.join_rules", "join_rule")), \(content("m.room.guest_access", "guest_access")), "
                    + content("m.room.history_visibility", "history_visibility"))
        }
        let named = try await server.createRoom(
            alice,
            [
                "name": "n", "topic": "t",
                "initial_state": [["type": "org.fabric.rule", "state_key": "", "content": ["v": 1]]],
            ])
        let state = "rooms/\(RulePath.segment(named))/state"
        let name = try await server.call(.get, "\(state)/m.room.name/", as: alice).json.field("name")?.textValue ?? "none"
        let topic = Self.canonical(try await server.call(.get, "\(state)/m.room.topic/", as: alice).json)
        let initial = Self.canonical(try await server.call(.get, "\(state)/org.fabric.rule/", as: alice).json)
        facts.append("named: m.room.name \(name), m.room.topic \(topic), org.fabric.rule \(initial)")
        return facts
    }

    /// Walks Bob through a refused send and join, an invite, a join and a leave, and an invite to a room with a name,
    /// topic, avatar, canonical alias and encryption that he rejects; Carol, who is not in Bob's room, tries to invite
    /// him into it; Bob's account-data writes make the `/sync`s after the invites and after the leave non-empty.
    static func membershipFacts(on server: some RuleServer) async throws -> [String] {
        let alice = try await server.user("alice")
        let bob = try await server.user("bob")
        let carol = try await server.user("carol")
        let room = try await server.createRoom(alice)
        let open = try await server.createRoom(alice, ["preset": "public_chat"])
        let roomPath = "rooms/\(RulePath.segment(room))"
        let since = try await server.since(bob)
        var facts: [String] = []
        facts.append(
            "non-member send: "
                + (try await server.call(.put, "\(roomPath)/send/m.room.message/n1", body: ["body": "x"], as: bob)).outcome)
        facts.append("join without invite: " + (try await server.call(.post, "\(roomPath)/join", body: [:], as: bob)).outcome)
        facts.append(
            "join public room: " + (try await server.call(.post, "rooms/\(RulePath.segment(open))/join", body: [:], as: carol)).outcome)
        facts.append(
            "invite: " + (try await server.call(.post, "\(roomPath)/invite", body: ["user_id": .string(bob.userId)], as: alice)).outcome)
        let described = try await server.createRoom(
            alice,
            [
                "name": "n", "topic": "t", "invite": [.string(bob.userId)],
                "initial_state": [
                    ["type": "m.room.avatar", "state_key": "", "content": ["url": "mxc://fabric.test/avatar"]],
                    ["type": "m.room.canonical_alias", "state_key": "", "content": ["alt_aliases": []]],
                    ["type": "m.room.encryption", "state_key": "", "content": ["algorithm": "m.megolm.v1.aes-sha2"]],
                ],
            ])
        let invited = try await server.sync(bob, since: since)
        func inviteState(_ id: String) -> String {
            let stripped = invited.json.field("rooms")?.field("invite")?.field(id)?.field("invite_state")?.field("events")?.arrayElements ?? []
            let labels = stripped.map { event -> String in
                let key = event.field("state_key")?.textValue ?? ""
                let label = key.isEmpty ? "-" : key == alice.userId ? "inviter" : key == bob.userId ? "invitee" : "other"
                return "\(event.field("type")?.textValue ?? "?") \(label)"
            }
            return labels.sorted().joined(separator: ",")
        }
        facts.append("invite state: " + inviteState(room))
        facts.append("invite state of a described room: " + inviteState(described))
        facts.append(
            "invite a joined user: "
                + (try await server.call(.post, "\(roomPath)/invite", body: ["user_id": .string(alice.userId)], as: alice)).outcome)
        facts.append(
            "invite by a non-member: "
                + (try await server.call(.post, "\(roomPath)/invite", body: ["user_id": .string(bob.userId)], as: carol)).outcome)
        try await server.wake(bob, step: "invited")
        let stillInvited = try await server.sync(bob, since: invited.json.field("next_batch")?.textValue)
        let invites = stillInvited.json.field("rooms")?.field("invite")
        facts.append("next sync while invited: invites listed again \(invites?.field(room) != nil || invites?.field(described) != nil)")
        facts.append("join: " + (try await server.call(.post, "\(roomPath)/join", body: [:], as: bob)).outcome)
        facts.append("join again: " + (try await server.call(.post, "\(roomPath)/join", body: [:], as: bob)).outcome)
        let joined = try await server.sync(bob, since: stillInvited.json.field("next_batch")?.textValue)
        let ownJoins = Self.timeline(joined, room: room, section: "join").filter {
            $0.field("type")?.textValue == "m.room.member" && $0.field("state_key")?.textValue == bob.userId
                && $0.field("content")?.field("membership")?.textValue == "join"
        }
        facts.append(
            "after join: joined \(joined.json.field("rooms")?.field("join")?.field(room) != nil), "
                + "invited \(joined.json.field("rooms")?.field("invite")?.field(room) != nil), own joins \(ownJoins.count)")
        facts.append("leave: " + (try await server.call(.post, "\(roomPath)/leave", body: [:], as: bob)).outcome)
        let left = try await server.sync(bob, since: joined.json.field("next_batch")?.textValue)
        let last = Self.timeline(left, room: room, section: "leave").last
        let ownLeave =
            last?.field("state_key")?.textValue == bob.userId && last?.field("content")?.field("membership")?.textValue == "leave"
        facts.append(
            "after leave: left \(left.json.field("rooms")?.field("leave")?.field(room) != nil), "
                + "last event \(ownLeave ? "own leave" : "other")")
        try await server.wake(bob, step: "left")
        let stillLeft = try await server.sync(bob, since: left.json.field("next_batch")?.textValue)
        facts.append("next sync after the leave: listed again \(stillLeft.json.field("rooms")?.field("leave")?.field(room) != nil)")
        facts.append("reject: " + (try await server.call(.post, "rooms/\(RulePath.segment(described))/leave", body: [:], as: bob)).outcome)
        let rejected = try await server.sync(bob, since: stillLeft.json.field("next_batch")?.textValue)
        let rejection = Self.timeline(rejected, room: described, section: "leave").last
        let ownRejection =
            rejection?.field("state_key")?.textValue == bob.userId
            && rejection?.field("content")?.field("membership")?.textValue == "leave"
        facts.append(
            "after reject: left \(rejected.json.field("rooms")?.field("leave")?.field(described) != nil), "
                + "invited \(rejected.json.field("rooms")?.field("invite")?.field(described) != nil), "
                + "last event \(ownRejection ? "own leave" : "other")")
        return facts
    }

    /// Alice creates a room inviting Bob with `is_direct: true`, another inviting him without it, and a third she invites
    /// him to afterwards through `/invite`; reads Bob's invite in each as Alice reads the room's state and as Bob's
    /// `/sync` shows its stripped invite state.
    static func directInviteFacts(on server: some RuleServer) async throws -> [String] {
        let alice = try await server.user("alice")
        let bob = try await server.user("bob")
        let since = try await server.since(bob)
        let direct = try await server.createRoom(alice, ["is_direct": true, "invite": [.string(bob.userId)]])
        let plain = try await server.createRoom(alice, ["invite": [.string(bob.userId)]])
        let later = try await server.createRoom(alice)
        _ = try await server.call(.post, "rooms/\(RulePath.segment(later))/invite", body: ["user_id": .string(bob.userId)], as: alice)
        let invited = try await server.sync(bob, since: since)
        var facts: [String] = []
        for (label, room) in [("direct", direct), ("not direct", plain), ("invited later", later)] {
            let read = try await server.call(.get, "rooms/\(RulePath.segment(room))/state/m.room.member/\(RulePath.segment(bob.userId))", as: alice).json
            let stripped = invited.json.field("rooms")?.field("invite")?.field(room)?.field("invite_state")?.field("events")?.arrayElements ?? []
            let own = stripped.first { $0.field("type")?.textValue == "m.room.member" && $0.field("state_key")?.textValue == bob.userId }
            facts.append(
                "\(label): inviter reads invite with is_direct \(Self.flag(read.field("is_direct"))), "
                    + "invitee's invite state is_direct \(Self.flag(own?.field("content")?.field("is_direct")))")
        }
        return facts
    }

    /// `true`, `false` or `none` for an optional JSON boolean.
    static func flag(_ value: JSONValue?) -> String {
        switch value {
        case .bool(let flag): "\(flag)"
        case nil: "none"
        default: "not a boolean"
        }
    }

    /// Joins a room the server does not hold through both join endpoints, with an ID naming the server's own name and
    /// a version-12 ID (`!` and 43 unpadded base64url characters) naming none.
    static func unknownRoomFacts(on server: some RuleServer) async throws -> [String] {
        let bob = try await server.user("bob")
        let serverName = String(bob.userId.drop(while: { $0 != ":" }).dropFirst())
        let rooms = [("own server", "!nosuchroom:\(serverName)"), ("version 12", "!" + String(repeating: "A", count: 43))]
        var facts: [String] = []
        for path in ["rooms/{id}/join", "join/{id}"] {
            for (label, room) in rooms {
                let endpoint = path.replacingOccurrences(of: "{id}", with: RulePath.segment(room))
                facts.append("\(path), \(label): " + (try await server.call(.post, endpoint, body: [:], as: bob)).outcome)
            }
        }
        return facts
    }

    /// Sends, invites, writes and reads state in a room the server does not hold, under an ID naming the server's own
    /// name made unique for the test and a version-12 ID naming none.
    static func unknownRoomRequestFacts(on server: some RuleServer) async throws -> [String] {
        let alice = try await server.user("alice")
        let bob = try await server.user("bob")
        let serverName = String(alice.userId.drop(while: { $0 != ":" }).dropFirst())
        let rooms = [
            ("own server", "!\(server.unique("nosuchroom")):\(serverName)"), ("version 12", "!" + String(repeating: "A", count: 43)),
        ]
        var facts: [String] = []
        for (label, room) in rooms {
            let path = "rooms/\(RulePath.segment(room))"
            let send = try await server.call(.put, "\(path)/send/m.room.message/u\(facts.count)", body: ["body": "x"], as: alice)
            facts.append("send, \(label): \(send.outcome)")
            let invite = try await server.call(.post, "\(path)/invite", body: ["user_id": .string(bob.userId)], as: alice)
            facts.append("invite, \(label): \(invite.outcome)")
            let write = try await server.call(.put, "\(path)/state/m.room.topic/", body: ["topic": "t"], as: alice)
            facts.append("state write, \(label): \(write.outcome)")
            facts.append("state read, \(label): " + (try await server.call(.get, "\(path)/state/m.room.topic/", as: alice)).outcome)
            facts.append("whole state read, \(label): " + (try await server.call(.get, "\(path)/state", as: alice)).outcome)
        }
        return facts
    }

    /// Bob joins and leaves a room of Alice's; then Carol, who has no membership in two other rooms of Alice's, leaves
    /// them, Carol leaves a room the server does not hold (an ID naming the server, made unique for the test), and Bob
    /// leaves his left room again; then Alice sets a topic in the second room Carol left. Account-data writes make
    /// each `/sync` after the leaves non-empty.
    static func leaveFacts(on server: some RuleServer) async throws -> [String] {
        let alice = try await server.user("alice")
        let bob = try await server.user("bob")
        let carol = try await server.user("carol")
        let serverName = String(alice.userId.drop(while: { $0 != ":" }).dropFirst())
        let room = try await server.createRoom(alice)
        let changed = try await server.createRoom(alice)
        let gone = try await server.createRoom(alice, ["invite": [.string(bob.userId)]])
        let unheld = "!\(server.unique("nosuchleave")):\(serverName)"
        func leave(_ id: String, as account: RuleAccount) async throws -> String {
            (try await server.call(.post, "rooms/\(RulePath.segment(id))/leave", body: [:], as: account)).outcome
        }
        _ = try await server.call(.post, "rooms/\(RulePath.segment(gone))/join", body: [:], as: bob)
        var facts = ["first leave: " + (try await leave(gone, as: bob))]
        let aliceSince = try await server.since(alice)
        let bobSince = try await server.since(bob)
        let carolSince = try await server.since(carol)
        facts.append("leave without a membership: " + (try await leave(room, as: carol)))
        facts.append("leave without a membership of the room changed later: " + (try await leave(changed, as: carol)))
        facts.append("leave of a room the server does not hold: " + (try await leave(unheld, as: carol)))
        facts.append("second leave: " + (try await leave(gone, as: bob)))
        let topic = try await server.call(.put, "rooms/\(RulePath.segment(changed))/state/m.room.topic/", body: ["topic": "t"], as: alice)
        facts.append("topic after the leave: " + topic.outcome)
        for account in [alice, bob, carol] {
            try await server.wake(account, step: "left")
        }
        let carolNext = try await server.sync(carol, since: carolSince)
        let bobNext = try await server.sync(bob, since: bobSince)
        let aliceNext = try await server.sync(alice, since: aliceSince)
        func listed(_ sync: RuleAnswer, _ id: String) -> Bool {
            sync.json.field("rooms")?.field("leave")?.field(id) != nil
        }
        facts.append(
            "next sync lists under leave: room without a membership \(listed(carolNext, room)), "
                + "room not held \(listed(carolNext, unheld)), room left twice \(listed(bobNext, gone))")
        let names = [alice.userId: "Alice", bob.userId: "Bob", carol.userId: "Carol"]
        func section(_ sync: RuleAnswer, _ id: String) -> String {
            guard let section = sync.json.field("rooms")?.field("leave")?.field(id) else {
                return "not listed"
            }
            let state = (section.field("state")?.field("events")?.arrayElements ?? []).map { event -> String in
                let key = event.field("state_key")?.textValue ?? ""
                let owner = key.isEmpty ? "" : " " + (names[key] ?? "other")
                let membership = event.field("content")?.field("membership")?.textValue.map { " " + $0 } ?? ""
                return (event.field("type")?.textValue ?? "?") + owner + membership
            }.sorted()
            return "timeline events \(Self.timeline(sync, room: id, section: "leave").count), state "
                + (state.isEmpty ? "none" : state.joined(separator: ","))
        }
        facts.append("room without a membership: " + section(carolNext, room))
        facts.append("room changed after the leave: " + section(carolNext, changed))
        facts.append("room not held: " + section(carolNext, unheld))
        facts.append("room left twice: " + section(bobNext, gone))
        let written = [room, changed, gone].flatMap { Self.timeline(aliceNext, room: $0, section: "join") }.filter {
            $0.field("type")?.textValue == "m.room.member" && [bob.userId, carol.userId].contains($0.field("state_key")?.textValue ?? "")
        }
        facts.append("membership events the leaves wrote: \(written.count)")
        for account in [bob, carol] {
            try await server.wake(account, step: "later")
        }
        let carolLater = try await server.sync(carol, since: carolNext.json.field("next_batch")?.textValue)
        let bobLater = try await server.sync(bob, since: bobNext.json.field("next_batch")?.textValue)
        let labels = [
            room: "room without a membership", changed: "room changed after the leave", unheld: "room not held",
            gone: "room left twice",
        ]
        let relisted = [carolLater, bobLater].flatMap { sync in
            (sync.json.field("rooms")?.field("leave")?.objectMembers ?? []).map { labels[$0.key.rawValue] ?? "another room" }
        }
        facts.append("later sync lists under leave: " + (relisted.isEmpty ? "none" : relisted.sorted().joined(separator: ",")))
        return facts
    }

    /// Sends a to-device message twice under one transaction, syncs from before and after it, then sends to `*`.
    static func toDeviceFacts(on server: some RuleServer) async throws -> [String] {
        let alice = try await server.user("alice")
        let bob = try await server.user("bob")
        let since = try await server.since(bob)
        let one = Self.toDevice(to: bob, device: bob.deviceId, content: ["n": 1])
        let first = try await server.call(.put, "sendToDevice/m.test/tx1", body: one, as: alice)
        let second = try await server.call(.put, "sendToDevice/m.test/tx1", body: one, as: alice)
        let delivered = try await server.sync(bob, since: since)
        let again = try await server.sync(bob, since: since)
        let later = try await server.sync(bob, since: delivered.json.field("next_batch")?.textValue)
        _ = try await server.call(.put, "sendToDevice/m.test/tx2", body: Self.toDevice(to: bob, device: "*", content: ["all": true]), as: alice)
        let everyDevice = try await server.sync(bob, since: later.json.field("next_batch")?.textValue)
        func describe(_ answer: RuleAnswer) -> String {
            let events = answer.json.field("to_device")?.field("events")?.arrayElements ?? []
            guard !events.isEmpty else {
                return "none"
            }
            return events.map { event in
                let sender = event.field("sender")?.textValue == alice.userId ? "sender" : "other"
                let content = String(decoding: (try? CanonicalJSON.encode(event.field("content") ?? .null)) ?? [], as: UTF8.self)
                return "\(event.field("type")?.textValue ?? "?") from \(sender) \(content)"
            }.joined(separator: " | ")
        }
        return [
            "sends: \(first.status),\(second.status)", "first sync: \(describe(delivered))", "same since again: \(describe(again))",
            "later since: \(describe(later))", "every device: \(describe(everyDevice))",
        ]
    }

    /// Uploads keys out of order, queries them, then one of two devices and both, and claims five times.
    static func keyFacts(on server: some RuleServer) async throws -> [String] {
        let alice = try await server.user("alice")
        let bob = try await server.user("bob")
        let device = bob.deviceId
        let deviceKeys: JSONValue = .object(
            JSONObject(members: [
                .init(key: "algorithms", value: ["m.olm.v1.curve25519-aes-sha2", "m.megolm.v1.aes-sha2"]),
                .init(key: "device_id", value: .string(device)),
                .init(
                    key: "keys",
                    value: .object(
                        JSONObject(members: [
                            .init(key: JSONKey("curve25519:\(device)"), value: "curve"), .init(key: JSONKey("ed25519:\(device)"), value: "ed"),
                        ]))),
                .init(key: "signatures", value: [:]), .init(key: "user_id", value: .string(bob.userId)),
            ]))
        let oneTimeKeys: JSONValue = [
            "signed_curve25519:K2": ["key": "k2", "signatures": [:]], "signed_curve25519:K0": ["key": "k0", "signatures": [:]],
            "signed_curve25519:K1": ["key": "k1", "signatures": [:]],
        ]
        let counts = { (answer: RuleAnswer) in answer.json.field("one_time_key_counts")?.field("signed_curve25519")?.integerValue ?? -1 }
        let first = try await server.call(.post, "keys/upload", body: ["device_keys": deviceKeys, "one_time_keys": oneTimeKeys], as: bob)
        let again = try await server.call(.post, "keys/upload", body: ["one_time_keys": oneTimeKeys], as: bob)
        let fallback = try await server.call(
            .post, "keys/upload",
            body: ["fallback_keys": ["signed_curve25519:F1": ["key": "f1", "fallback": true, "signatures": [:]]]], as: bob)
        func left() async throws -> String {
            let sync = try await server.sync(bob, since: nil).json
            let count = sync.field("device_one_time_keys_count")?.field("signed_curve25519")?.integerValue ?? -1
            let unused = sync.field("device_unused_fallback_key_types")?.arrayElements?.compactMap(\.textValue) ?? []
            return "\(count) left, unused fallback \(unused.isEmpty ? "none" : unused.joined(separator: ","))"
        }
        var facts = ["uploads: \(counts(first)),\(counts(again)),\(counts(fallback))", "sync: \(try await left())"]
        let query = try await server.call(.post, "keys/query", body: ["device_keys": .object(JSONObject(members: [.init(key: JSONKey(bob.userId), value: [])]))], as: alice)
        let answered = query.json.field("device_keys")?.field(bob.userId)?.field(device)
        facts.append("query answers the uploaded keys: \(Self.canonical(answered?.removing(["unsigned"])) == Self.canonical(deviceKeys))")
        let second = try await server.login(bob)
        let secondKeys: JSONValue = [
            "device_keys": [
                "user_id": .string(bob.userId), "device_id": .string(second.deviceId),
                "algorithms": ["m.olm.v1.curve25519-aes-sha2"], "keys": [:], "signatures": [:],
            ]
        ]
        _ = try await server.call(.post, "keys/upload", body: secondKeys, as: second)
        func queried(naming wanted: [JSONValue]) async throws -> String {
            let body: JSONValue = ["device_keys": .object(JSONObject(members: [.init(key: JSONKey(bob.userId), value: .array(wanted))]))]
            let devices = try await server.call(.post, "keys/query", body: body, as: alice).json.field("device_keys")?.field(bob.userId)?
                .objectMembers?.map(\.key.rawValue) ?? []
            return devices.map { $0 == device ? "first" : $0 == second.deviceId ? "second" : "other" }.sorted().joined(separator: ",")
        }
        facts.append("query naming the first device: " + (try await queried(naming: [.string(device)])))
        facts.append("query naming none: " + (try await queried(naming: [])))
        let claim: JSONValue = [
            "one_time_keys": .object(
                JSONObject(members: [
                    .init(key: JSONKey(bob.userId), value: .object(JSONObject(members: [.init(key: JSONKey(device), value: "signed_curve25519")])))
                ]))
        ]
        for _ in 0..<5 {
            let claimed = try await server.call(.post, "keys/claim", body: claim, as: alice)
            let key = claimed.json.field("one_time_keys")?.field(bob.userId)?.field(device)?.objectMembers?.first
            let label = (key?.key.rawValue ?? "nothing") + (key?.value.field("fallback") == true ? " fallback" : "")
            facts.append("claim: \(label), \(try await left())")
        }
        let unknown: JSONValue = [
            "one_time_keys": .object(
                JSONObject(members: [
                    .init(key: JSONKey(bob.userId), value: ["NODEVICE": "signed_curve25519"])
                ]))
        ]
        let none = try await server.call(.post, "keys/claim", body: unknown, as: alice)
        let nothing = none.json.field("one_time_keys")?.field(bob.userId)?.field("NODEVICE") == nil
        facts.append("unknown device: \(nothing ? "nothing" : "a key")")
        return facts
    }

    /// Bob uploads signed device keys and his cross-signing keys, Alice and Bob query them, Bob uploads keys again
    /// (the same, then another master without user-interactive auth) and signs his device with the self-signing key,
    /// then replaces his identity with the password stage; each step's answer is a fact.
    static func crossSigningFacts(on server: some RuleServer) async throws -> [String] {
        let alice = try await server.user("alice")
        let bob = try await server.user("bob")
        let device = Curve25519.Signing.PrivateKey()
        let master = Curve25519.Signing.PrivateKey()
        let selfSigning = Curve25519.Signing.PrivateKey()
        let userSigning = Curve25519.Signing.PrivateKey()
        let otherMaster = Curve25519.Signing.PrivateKey()
        let unsignedDevice: JSONValue = [
            "algorithms": ["m.olm.v1.curve25519-aes-sha2", "m.megolm.v1.aes-sha2"], "device_id": .string(bob.deviceId),
            "keys": .object(
                JSONObject(members: [
                    .init(key: JSONKey("curve25519:\(bob.deviceId)"), value: "curve"),
                    .init(key: JSONKey("ed25519:\(bob.deviceId)"), value: .string(Self.publicKey(device))),
                ])),
            "user_id": .string(bob.userId),
        ]
        let deviceKeys = try Self.signed(unsignedDevice, by: device, keyId: bob.deviceId, user: bob.userId)
        let masterKey = try Self.crossSigningKey(master, usage: "master", user: bob.userId, signer: nil)
        let selfSigningKey = try Self.crossSigningKey(selfSigning, usage: "self_signing", user: bob.userId, signer: master)
        let userSigningKey = try Self.crossSigningKey(userSigning, usage: "user_signing", user: bob.userId, signer: master)
        _ = try await server.call(.post, "keys/upload", body: ["device_keys": deviceKeys], as: bob)
        let before = try await server.sync(bob, since: nil).json.field("next_batch")?.textValue
        let upload: JSONValue = ["master_key": masterKey, "self_signing_key": selfSigningKey, "user_signing_key": userSigningKey]
        let first = try await server.call(.post, "keys/device_signing/upload", body: upload, as: bob)
        var facts = ["first upload: \(first.outcome)"]
        let changed = try await server.sync(bob, since: before).json.field("device_lists")?.field("changed")?.arrayElements ?? []
        facts.append("upload changes bob's device list: \(changed.contains(.string(bob.userId)))")
        let query: JSONValue = ["device_keys": .object(JSONObject(members: [.init(key: JSONKey(bob.userId), value: [])]))]
        for (name, caller) in [("alice", alice), ("bob", bob)] {
            let answer = try await server.call(.post, "keys/query", body: query, as: caller).json
            let masterAnswered = answer.field("master_keys")?.field(bob.userId)
            let selfAnswered = answer.field("self_signing_keys")?.field(bob.userId)
            let userAnswered = answer.field("user_signing_keys")?.field(bob.userId)
            facts.append(
                "\(name)'s query: master \(Self.canonical(masterAnswered) == Self.canonical(masterKey)), "
                    + "self-signing \(Self.canonical(selfAnswered) == Self.canonical(selfSigningKey)), "
                    + "user-signing \(userAnswered == nil ? "absent" : String(Self.canonical(userAnswered) == Self.canonical(userSigningKey)))")
        }
        let again = try await server.call(.post, "keys/device_signing/upload", body: upload, as: bob)
        facts.append("same keys again: \(again.outcome)")
        let replacement: JSONValue = ["master_key": try Self.crossSigningKey(otherMaster, usage: "master", user: bob.userId, signer: nil)]
        let replaced = try await server.call(.post, "keys/device_signing/upload", body: replacement, as: bob)
        facts.append("another master: \(replaced.outcome) \(Self.stages(replaced)) session \(replaced.json.field("session")?.textValue != nil)")
        let beforeSignature = try await server.sync(bob, since: nil).json.field("next_batch")?.textValue
        let signature = try Self.signed(unsignedDevice, by: selfSigning, keyId: Self.publicKey(selfSigning), user: bob.userId)
        let signatures: JSONValue = .object(
            JSONObject(members: [.init(key: JSONKey(bob.userId), value: .object(JSONObject(members: [.init(key: JSONKey(bob.deviceId), value: signature)])))]))
        let signed = try await server.call(.post, "keys/signatures/upload", body: signatures, as: bob)
        facts.append("signature upload: \(signed.outcome), failures \(Self.keys(signed.json.field("failures") ?? [:]).isEmpty ? "none" : "some")")
        let signedChange = try await server.sync(bob, since: beforeSignature).json.field("device_lists")?.field("changed")?.arrayElements ?? []
        facts.append("signature changes bob's device list: \(signedChange.contains(.string(bob.userId)))")
        let answered = try await server.call(.post, "keys/query", body: query, as: alice).json.field("device_keys")?.field(bob.userId)?.field(bob.deviceId)
        let carried = answered?.field("signatures")?.field(bob.userId)?.field("ed25519:\(Self.publicKey(selfSigning))")
        let own = answered?.field("signatures")?.field(bob.userId)?.field("ed25519:\(bob.deviceId)")
        facts.append("device keys carry: self-signing \(carried != nil), own \(own != nil)")
        let newSelfSigning = Curve25519.Signing.PrivateKey()
        let newUserSigning = Curve25519.Signing.PrivateKey()
        let newMasterKey = try Self.crossSigningKey(otherMaster, usage: "master", user: bob.userId, signer: nil)
        let newSelfSigningKey = try Self.crossSigningKey(newSelfSigning, usage: "self_signing", user: bob.userId, signer: otherMaster)
        let auth: JSONValue = [
            "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(bob.userId)], "password": .string(bob.password),
        ]
        let authenticated: JSONValue = [
            "auth": auth, "master_key": newMasterKey, "self_signing_key": newSelfSigningKey,
            "user_signing_key": try Self.crossSigningKey(newUserSigning, usage: "user_signing", user: bob.userId, signer: otherMaster),
        ]
        let replacedWithAuth = try await server.call(.post, "keys/device_signing/upload", body: authenticated, as: bob)
        facts.append("another master with the password stage: \(replacedWithAuth.outcome)")
        let afterReplacement = try await server.call(.post, "keys/query", body: query, as: alice).json
        let newMasterAnswered = afterReplacement.field("master_keys")?.field(bob.userId)
        let newSelfAnswered = afterReplacement.field("self_signing_keys")?.field(bob.userId)
        facts.append(
            "alice's query after it: master \(Self.canonical(newMasterAnswered) == Self.canonical(newMasterKey)), "
                + "self-signing \(Self.canonical(newSelfAnswered) == Self.canonical(newSelfSigningKey))")
        return facts
    }

    /// The unpadded base64 public key of `key`, as Matrix writes Ed25519 keys.
    static func publicKey(_ key: Curve25519.Signing.PrivateKey) -> String {
        key.publicKey.rawRepresentation.base64EncodedString().replacingOccurrences(of: "=", with: "")
    }

    /// `object` signed by `key` as `ed25519:<keyId>` of `user`: the canonical JSON of the object without `signatures`
    /// and `unsigned`, signed, the signature added under `signatures`.
    static func signed(_ object: JSONValue, by key: Curve25519.Signing.PrivateKey, keyId: String, user: String) throws -> JSONValue {
        let bytes = try CanonicalJSON.encode(object.removing(["signatures", "unsigned"]))
        let signature = try key.signature(for: Data(bytes)).base64EncodedString().replacingOccurrences(of: "=", with: "")
        let existing = object.field("signatures") ?? [:]
        let mine = (existing.field(user) ?? [:]).setting("ed25519:\(keyId)", to: .string(signature))
        return object.setting("signatures", to: existing.setting(user, to: mine))
    }

    /// A cross-signing key of `user` with `usage`, signed by `signer` (the master key) when there is one.
    static func crossSigningKey(_ key: Curve25519.Signing.PrivateKey, usage: String, user: String, signer: Curve25519.Signing.PrivateKey?)
        throws -> JSONValue
    {
        let identifier = Self.publicKey(key)
        let unsigned: JSONValue = [
            "keys": .object(JSONObject(members: [.init(key: JSONKey("ed25519:\(identifier)"), value: .string(identifier))])), "usage": [.string(usage)],
            "user_id": .string(user),
        ]
        guard let signer else {
            return unsigned
        }
        return try Self.signed(unsigned, by: signer, keyId: Self.publicKey(signer), user: user)
    }

    /// Bob shares a room with Alice, Carol is in no room; all three upload device keys, then Alice's and Carol's next
    /// `/sync` and the initial `/sync` of each of the three name whose device list changed.
    static func deviceListFacts(on server: some RuleServer) async throws -> [String] {
        let alice = try await server.user("alice")
        let bob = try await server.user("bob")
        let carol = try await server.user("carol")
        let room = try await server.createRoom(alice, ["invite": [.string(bob.userId)]])
        _ = try await server.call(.post, "rooms/\(RulePath.segment(room))/join", body: [:], as: bob)
        let aliceSince = try await server.since(alice)
        let carolSince = try await server.since(carol)
        for account in [alice, bob, carol] {
            let keys: JSONValue = [
                "device_keys": [
                    "user_id": .string(account.userId), "device_id": .string(account.deviceId),
                    "algorithms": ["m.olm.v1.curve25519-aes-sha2"], "keys": [:], "signatures": [:],
                ]
            ]
            _ = try await server.call(.post, "keys/upload", body: keys, as: account)
        }
        let names = [alice.userId: "alice", bob.userId: "bob", carol.userId: "carol"]
        var facts: [String] = []
        func changed(_ sync: RuleAnswer) -> String {
            let users = sync.json.field("device_lists")?.field("changed")?.arrayElements?.compactMap(\.textValue) ?? []
            return users.map { names[$0] ?? "someone else" }.sorted().joined(separator: ",")
        }
        for (name, viewer, since) in [("alice", alice, aliceSince), ("carol", carol, carolSince)] {
            facts.append("\(name) sees: " + changed(try await server.sync(viewer, since: since)))
        }
        for (name, viewer) in [("alice", alice), ("bob", bob), ("carol", carol)] {
            facts.append("\(name)'s initial sync: " + changed(try await server.sync(viewer, since: nil)))
        }
        return facts
    }

    /// Global and room account data, the caller's and another user's.
    static func accountDataFacts(on server: some RuleServer) async throws -> [String] {
        let alice = try await server.user("alice")
        let bob = try await server.user("bob")
        let since = try await server.since(bob)
        let mine = "user/\(RulePath.segment(bob.userId))"
        var facts = ["no token: " + (try await server.call(.get, "\(mine)/account_data/m.x", as: nil)).outcome]
        facts.append("never written: " + (try await server.call(.get, "\(mine)/account_data/m.x", as: bob)).outcome)
        facts.append("write: " + (try await server.call(.put, "\(mine)/account_data/m.x", body: ["v": 1], as: bob)).outcome)
        facts.append("read: " + Self.canonical((try await server.call(.get, "\(mine)/account_data/m.x", as: bob)).json))
        facts.append("other user writes: " + (try await server.call(.put, "\(mine)/account_data/m.x", body: ["v": 2], as: alice)).outcome)
        facts.append("other user reads: " + (try await server.call(.get, "\(mine)/account_data/m.x", as: alice)).outcome)
        let next = try await server.sync(bob, since: since)
        facts.append("next sync: " + Self.types(next.json.field("account_data")))
        let after = try await server.sync(bob, since: next.json.field("next_batch")?.textValue)
        facts.append("sync after: " + Self.types(after.json.field("account_data")))
        let room = try await server.createRoom(bob)
        let roomSince = try await server.since(bob)
        let roomPath = "\(mine)/rooms/\(RulePath.segment(room))/account_data/m.y"
        facts.append("room write: " + (try await server.call(.put, roomPath, body: ["w": 1], as: bob)).outcome)
        facts.append("room read: " + Self.canonical((try await server.call(.get, roomPath, as: bob)).json))
        let roomSync = try await server.sync(bob, since: roomSince)
        facts.append("room sync: " + Self.types(roomSync.json.field("rooms")?.field("join")?.field(room)?.field("account_data")))
        let elsewhere = try await server.createRoom(alice)
        facts.append(
            "room write elsewhere: "
                + (try await server.call(.put, "\(mine)/rooms/\(RulePath.segment(elsewhere))/account_data/m.z", body: ["z": 1], as: bob))
                .outcome)
        return facts
    }

    /// Pages of `/messages` back from a capped window's `prev_batch` and forwards from a `since`.
    static func historyFacts(on server: some RuleServer) async throws -> [String] {
        let alice = try await server.user("alice")
        let bob = try await server.user("bob")
        let stranger = try await server.user("stranger")
        let room = try await server.createRoom(alice, ["invite": [.string(bob.userId)]])
        let roomPath = "rooms/\(RulePath.segment(room))"
        _ = try await server.call(.post, "\(roomPath)/join", body: [:], as: bob)
        let since = try await server.since(bob)
        for number in 1...15 {
            _ = try await server.call(.put, "\(roomPath)/send/m.room.message/h\(number)", body: ["body": .string("h\(number)")], as: alice)
        }
        let capped = try await server.sync(bob, since: since)
        let timeline = capped.json.field("rooms")?.field("join")?.field(room)?.field("timeline")
        let prevBatch = timeline?.field("prev_batch")?.textValue ?? ""
        func page(_ query: [String: String], as account: RuleAccount) async throws -> RuleAnswer {
            try await server.call(.get, "\(roomPath)/messages", query: query, body: nil, as: account)
        }
        func bodies(_ answer: RuleAnswer) -> String {
            (answer.json.field("chunk")?.arrayElements ?? []).map { event in
                event.field("content")?.field("body")?.textValue ?? (event.field("type")?.textValue == "m.room.member" ? "a membership" : "other")
            }.joined(separator: ",")
        }
        let back = try await page(["from": prevBatch, "dir": "b", "limit": "3"], as: bob)
        let next = try await page(["from": back.json.field("end")?.textValue ?? "", "dir": "b", "limit": "3"], as: bob)
        let whole = try await page(["from": prevBatch, "dir": "b", "limit": "100"], as: bob)
        let past = try await page(["from": whole.json.field("end")?.textValue ?? "", "dir": "b", "limit": "100"], as: bob)
        let forwards = try await page(["from": since, "dir": "f", "limit": "2"], as: bob)
        let refused = try await page(["dir": "b", "limit": "3"], as: stranger)
        return [
            "window: \(timeline?.field("events")?.arrayElements?.count ?? 0) events, limited \(timeline?.field("limited") == true)",
            "page back: \(bodies(back)), end \(back.json.field("end") != nil)",
            "next page: \(bodies(next)), end \(next.json.field("end") != nil)",
            "to the start: last \(whole.json.field("chunk")?.arrayElements?.last?.field("type")?.textValue ?? "none"), end \(whole.json.field("end") != nil)",
            "past the start: \(past.json.field("chunk")?.arrayElements?.count ?? -1) events, end \(past.json.field("end") != nil)",
            "forwards: \(bodies(forwards))", "stranger: \(refused.outcome)",
        ]
    }

    /// Read receipts of the user's other device as the next `/sync`s of the room's members give them.
    static func receiptFacts(on server: some RuleServer) async throws -> [String] {
        let alice = try await server.user("alice")
        let bob = try await server.user("bob")
        let room = try await server.createRoom(alice, ["invite": [.string(bob.userId)]])
        let roomPath = "rooms/\(RulePath.segment(room))"
        _ = try await server.call(.post, "\(roomPath)/join", body: [:], as: bob)
        var events: [String: String] = [:]
        for number in 1...3 {
            let sent = try await server.call(.put, "\(roomPath)/send/m.room.message/r\(number)", body: ["body": .string("r\(number)")], as: alice)
            events[sent.json.field("event_id")?.textValue ?? ""] = "r\(number)"
        }
        var roots: [String: String] = [:]
        for (reply, root) in [("t1", "r1"), ("t2", "r2"), ("t3", "r1")] {
            let rootId = events.first { $0.value == root }?.key ?? ""
            let content: JSONValue = ["body": .string(reply), "m.relates_to": ["rel_type": "m.thread", "event_id": .string(rootId)]]
            let sent = try await server.call(.put, "\(roomPath)/send/m.room.message/\(reply)", body: content, as: alice)
            events[sent.json.field("event_id")?.textValue ?? ""] = reply
            roots[reply] = rootId
        }
        let elsewhere = try await server.login(bob)
        let aliceSince = try await server.since(alice)
        let bobSince = try await server.since(bob)
        func receipts(_ sync: RuleAnswer) -> String {
            let ephemeral = sync.json.field("rooms")?.field("join")?.field(room)?.field("ephemeral")?.field("events")?.arrayElements ?? []
            let found = ephemeral.filter { $0.field("type")?.textValue == "m.receipt" }.flatMap { event -> [String] in
                (event.field("content")?.objectMembers ?? []).flatMap { marked in
                    (marked.value.objectMembers ?? []).flatMap { type in
                        (type.value.objectMembers ?? []).map { user in
                            let thread = user.value.field("thread_id")?.textValue.map { " thread \(events[$0] ?? "?")" } ?? ""
                            return "\(events[marked.key.rawValue] ?? "?") \(type.key.rawValue) \(user.key.rawValue == bob.userId ? "bob" : "someone")\(thread)"
                        }
                    }
                }
            }
            return found.isEmpty ? "none" : found.sorted().joined(separator: ",")
        }
        func read(_ text: String, type: String) async throws -> String {
            let event = events.first { $0.value == text }?.key ?? ""
            return try await server.call(.post, "\(roomPath)/receipt/\(type)/\(RulePath.segment(event))", body: [:], as: elsewhere).outcome
        }
        var facts = ["read: " + (try await read("r2", type: "m.read"))]
        let aliceSees = try await server.sync(alice, since: aliceSince)
        facts.append("alice sees: " + receipts(aliceSees))
        facts.append("read again: " + (try await read("r3", type: "m.read")))
        let bobSees = try await server.sync(bob, since: bobSince)
        facts.append("bob sees: " + receipts(bobSees))
        let aliceBeforePrivate = try await server.sync(alice, since: aliceSees.json.field("next_batch")?.textValue)
        facts.append("private: " + (try await read("r3", type: "m.read.private")))
        let bobPrivate = try await server.sync(bob, since: bobSees.json.field("next_batch")?.textValue)
        facts.append("bob sees private: " + receipts(bobPrivate))
        try await server.wake(alice, step: "after private")
        let alicePrivate = try await server.sync(alice, since: aliceBeforePrivate.json.field("next_batch")?.textValue)
        facts.append("alice sees private: " + receipts(alicePrivate))
        for reply in ["t1", "t2", "t3"] {
            let event = events.first { $0.value == reply }?.key ?? ""
            let body: JSONValue = ["thread_id": .string(roots[reply] ?? "")]
            let threaded = try await server.call(.post, "\(roomPath)/receipt/m.read/\(RulePath.segment(event))", body: body, as: elsewhere)
            facts.append("threaded \(reply): \(threaded.outcome)")
        }
        facts.append("alice's initial sync sees: " + receipts(try await server.sync(alice, since: nil)))
        let unknown = try await server.call(.post, "\(roomPath)/receipt/m.read/\(RulePath.segment("$unknown"))", body: [:], as: elsewhere)
        facts.append("unknown event: " + unknown.outcome)
        let stranger = try await server.user("stranger")
        let event = events.first { $0.value == "r1" }?.key ?? ""
        let outsider = try await server.call(.post, "\(roomPath)/receipt/m.read/\(RulePath.segment(event))", body: [:], as: stranger)
        facts.append("not joined: " + outsider.outcome)
        return facts
    }

    /// The joined rooms of a `/sync` with and without an inline room filter.
    static func roomFilterFacts(on server: some RuleServer) async throws -> [String] {
        let alice = try await server.user("alice")
        let first = try await server.createRoom(alice)
        let second = try await server.createRoom(alice)
        func joined(_ answer: RuleAnswer) -> String {
            let ids = (answer.json.field("rooms")?.field("join")?.objectMembers ?? []).map(\.key.rawValue)
            return [first, second].filter { ids.contains($0) }.map { $0 == first ? "first" : "second" }.joined(separator: ",")
        }
        let unfiltered = try await server.call(.get, "sync", query: ["timeout": "0"], body: nil, as: alice)
        let filter: JSONValue = ["room": ["rooms": [.string(second)]]]
        let filtered = try await server.call(
            .get, "sync", query: ["timeout": "0", "filter": String(decoding: filter.encoded(), as: UTF8.self)], body: nil, as: alice)
        return ["unfiltered: " + joined(unfiltered), "filtered: " + joined(filtered)]
    }

    /// The registration stages, and token refusals of `whoami`.
    static func registrationFacts(on server: some RuleServer) async throws -> [String] {
        let alice = try await server.user("alice")
        let username = server.unique("newcomer")
        let request: JSONValue = ["username": .string(username), "password": "pw-newcomer-1"]
        let challenge = try await server.call(.post, "register", body: request, as: nil)
        let session = challenge.json.field("session") ?? .null
        let wrong = try await server.call(
            .post, "register", body: request.setting("auth", to: ["type": "m.login.registration_token", "token": "wrong", "session": session]),
            as: nil)
        let unknown = try await server.call(
            .post, "register",
            body: request.setting("auth", to: ["type": "m.login.registration_token", "token": "wrong", "session": "nosuchsession"]), as: nil)
        let localpart = String(alice.userId.dropFirst().prefix { $0 != ":" })
        let taken = try await server.call(.post, "register", body: ["username": .string(localpart), "password": "pw-x-1"], as: nil)
        let stranger = RuleAccount(userId: alice.userId, deviceId: alice.deviceId, token: "no-such-token", password: "")
        let whoami = try await server.call(.get, "account/whoami", as: alice)
        return [
            "challenge: \(challenge.status), stages \(Self.stages(challenge)), session \(challenge.json.field("session")?.textValue != nil)",
            "wrong token: \(wrong.outcome), stages \(Self.stages(wrong))", "unknown session: \(unknown.outcome)",
            "taken username: \(taken.outcome)",
            "unknown token: " + (try await server.call(.get, "account/whoami", as: stranger)).outcome,
            "no token: " + (try await server.call(.get, "account/whoami", as: nil)).outcome,
            "whoami: " + Self.keys(whoami.json),
        ]
    }

    /// A guest registers and joins, and is refused rooms without `can_join` guest access it was invited to.
    static func guestFacts(on server: some RuleServer) async throws -> [String] {
        let alice = try await server.user("alice")
        let registered = try await server.call(.post, "register", query: ["kind": "guest"], body: [:], as: nil)
        let guest = try await server.guest()
        let whoami = try await server.call(.get, "account/whoami", as: guest)
        let open = try await server.createRoom(alice, ["preset": "public_chat"])
        let invited = try await server.createRoom(alice, ["invite": [.string(guest.userId)]])
        let closed = try await server.createRoom(
            alice,
            [
                "invite": [.string(guest.userId)],
                "initial_state": [["type": "m.room.guest_access", "state_key": "", "content": ["guest_access": "forbidden"]]],
            ])
        let invitedOpen = try await server.createRoom(alice, ["preset": "public_chat", "invite": [.string(guest.userId)]])
        func join(_ room: String) async throws -> String {
            (try await server.call(.post, "rooms/\(RulePath.segment(room))/join", body: [:], as: guest)).outcome
        }
        return [
            "register: " + Self.keys(registered.json), "whoami: " + Self.keys(whoami.json),
            "join public room: " + (try await join(open)), "join invited room: " + (try await join(invited)),
            "join invited room without guest access: " + (try await join(closed)),
            "join invited public room: " + (try await join(invitedOpen)),
        ]
    }

    /// The default upgrade with the guest's own localpart and with another username.
    static func upgradeFacts(on server: some RuleServer) async throws -> [String] {
        let guest = try await server.guest()
        let localpart = String(guest.userId.dropFirst().prefix { $0 != ":" })
        let own = try await server.call(
            .post, "register", body: ["username": .string(localpart), "password": "pw-up-1", "guest_access_token": .string(guest.token)],
            as: nil)
        let username = server.unique("upgraded")
        let other: JSONValue = ["username": .string(username), "password": "pw-up-1", "guest_access_token": .string(guest.token)]
        let challenge = try await server.call(.post, "register", body: other, as: nil)
        let registration = server is ModelRuleServer ? "model-registration-token" : (server as? TuwunelRuleServer)?.tenant.registrationToken ?? ""
        let done = try await server.call(
            .post, "register",
            body: other.setting(
                "auth",
                to: ["type": "m.login.registration_token", "token": .string(registration), "session": challenge.json.field("session") ?? .null]),
            as: nil)
        let named = done.json.field("user_id")?.textValue?.hasPrefix("@\(username):") ?? false
        let whoami = try await server.call(.get, "account/whoami", as: guest)
        return [
            "own localpart: \(own.outcome)", "other username: \(challenge.status), stages \(Self.stages(challenge))",
            "after the stage: \(done.status), the named user \(named)",
            "guest after: is_guest \(whoami.json.field("is_guest") == true)",
        ]
    }

    /// A guest made full keeps its token.
    static func keptTokenFacts(on server: some RuleServer) async throws -> [String] {
        let guest = try await server.guest()
        try await server.makeFull(guest)
        let whoami = try await server.call(.get, "account/whoami", as: guest)
        return [
            "old token: \(whoami.status)", "same user: \(whoami.json.field("user_id")?.textValue == guest.userId)",
            "same device: \(whoami.json.field("device_id")?.textValue == guest.deviceId)",
        ]
    }

    /// Alice's event as Bob's incremental sync gives it.
    static func eventFacts(on server: some RuleServer) async throws -> [String] {
        let alice = try await server.user("alice")
        let bob = try await server.user("bob")
        let room = try await server.createRoom(alice, ["invite": [.string(bob.userId)]])
        _ = try await server.call(.post, "rooms/\(RulePath.segment(room))/join", body: [:], as: bob)
        let since = try await server.since(bob)
        _ = try await server.call(.put, "rooms/\(RulePath.segment(room))/send/m.room.message/e1", body: ["body": "x"], as: alice)
        let sync = try await server.sync(bob, since: since)
        let event = Self.timeline(sync, room: room, section: "join").last { $0.field("type")?.textValue == "m.room.message" }
        return [
            "members: " + Self.keys(event?.removing(["unsigned"]) ?? .null),
            "transaction ID for another user: \(event?.field("unsigned")?.field("transaction_id") != nil)",
        ]
    }

    /// Writes and reads state as a member, as an invitee, as a stranger and as a former member.
    static func stateFacts(on server: some RuleServer) async throws -> [String] {
        let alice = try await server.user("alice")
        let bob = try await server.user("bob")
        let carol = try await server.user("carol")
        let dave = try await server.user("dave")
        let room = try await server.createRoom(alice, ["invite": [.string(bob.userId), .string(dave.userId)]])
        let state = "rooms/\(RulePath.segment(room))/state"
        let first = try await server.call(.put, "\(state)/m.room.topic/", body: ["topic": "first"], as: alice)
        let second = try await server.call(.put, "\(state)/m.room.topic/", body: ["topic": "second"], as: alice)
        let keyed = try await server.call(.put, "\(state)/org.fabric.rule/k", body: ["v": 1], as: alice)
        return [
            "write: \(first.outcome),\(second.outcome)",
            "read: " + Self.canonical(try await server.call(.get, "\(state)/m.room.topic/", as: alice).json),
            "keyed write: \(keyed.outcome)",
            "keyed read: " + Self.canonical(try await server.call(.get, "\(state)/org.fabric.rule/k", as: alice).json),
            "other key: " + (try await server.call(.get, "\(state)/org.fabric.rule/", as: alice)).outcome,
            "never written: " + (try await server.call(.get, "\(state)/m.room.name/", as: alice)).outcome,
            "invitee write: " + (try await server.call(.put, "\(state)/m.room.topic/", body: ["topic": "b"], as: bob)).outcome,
            "invitee read: " + (try await server.call(.get, "\(state)/m.room.topic/", as: bob)).outcome,
            "stranger read: " + (try await server.call(.get, "\(state)/m.room.topic/", as: carol)).outcome,
            "stranger reads the whole state: " + (try await server.call(.get, state, as: carol)).outcome,
            "former member leaves: " + (try await server.call(.post, "rooms/\(RulePath.segment(room))/join", body: [:], as: dave)).outcome
                + "," + (try await server.call(.post, "rooms/\(RulePath.segment(room))/leave", body: [:], as: dave)).outcome,
            "former member read: " + Self.canonical(try await server.call(.get, "\(state)/m.room.topic/", as: dave).json),
            "former member reads the whole state: " + (try await server.call(.get, state, as: dave)).outcome,
        ]
    }

    /// Alice sends twelve messages w1 to w12 in a new room; her initial `/sync`, Bob's after he joins, Alice's after a
    /// thirteenth, and Alice's after a topic change and twelve more, w14 to w25.
    static func windowFacts(on server: some RuleServer) async throws -> [String] {
        let alice = try await server.user("alice")
        let bob = try await server.user("bob")
        let room = try await server.createRoom(alice, ["invite": [.string(bob.userId)]])
        let roomPath = "rooms/\(RulePath.segment(room))"
        for number in 1...12 {
            _ = try await server.call(.put, "\(roomPath)/send/m.room.message/w\(number)", body: ["body": .string("w\(number)")], as: alice)
        }
        let initial = try await server.sync(alice, since: nil)
        let bobSince = try await server.since(bob)
        _ = try await server.call(.post, "\(roomPath)/join", body: [:], as: bob)
        let joined = try await server.sync(bob, since: bobSince)
        _ = try await server.call(.put, "\(roomPath)/send/m.room.message/w13", body: ["body": "w13"], as: alice)
        let later = try await server.sync(alice, since: initial.json.field("next_batch")?.textValue)
        _ = try await server.call(.put, "\(roomPath)/state/m.room.topic/", body: ["topic": "gap"], as: alice)
        for number in 14...25 {
            _ = try await server.call(.put, "\(roomPath)/send/m.room.message/w\(number)", body: ["body": .string("w\(number)")], as: alice)
        }
        let gap = try await server.sync(alice, since: later.json.field("next_batch")?.textValue)
        func label(_ event: JSONValue?) -> String {
            if event?.field("type")?.textValue == "m.room.member" {
                return event?.field("state_key")?.textValue == bob.userId ? "Bob's join" : "a membership"
            }
            return event?.field("content")?.field("body")?.textValue ?? "none"
        }
        func window(_ sync: RuleAnswer) -> String {
            let section = sync.json.field("rooms")?.field("join")?.field(room)
            let events = Self.timeline(sync, room: room, section: "join")
            return "\(events.count) events, limited \(section?.field("timeline")?.field("limited") == true), "
                + "first \(label(events.first)), last \(label(events.last))"
        }
        func state(_ sync: RuleAnswer) -> String {
            let events = sync.json.field("rooms")?.field("join")?.field(room)?.field("state")?.field("events")?.arrayElements ?? []
            return events.map { event in
                let key = event.field("state_key")?.textValue ?? ""
                let owner = key.isEmpty ? "" : key == alice.userId ? " Alice" : key == bob.userId ? " Bob" : " other"
                return (event.field("type")?.textValue ?? "?") + owner
            }.sorted().joined(separator: ",")
        }
        return [
            "initial: \(window(initial)); state \(state(initial))", "joined since: \(window(joined)); state \(state(joined))",
            "joined before: \(window(later)); state \(state(later))",
            "thirteen since: \(window(gap)); state \(state(gap))",
        ]
    }

    /// Alice makes three rooms with a topic and sets their history visibility to `world_readable`, to `invited` with
    /// Bob invited and to `joined` with Dave invited, who joins and leaves; Carol, a stranger, Bob and Dave read a piece
    /// of state and the whole state.
    static func visibilityFacts(on server: some RuleServer) async throws -> [String] {
        let alice = try await server.user("alice")
        let bob = try await server.user("bob")
        let carol = try await server.user("carol")
        let dave = try await server.user("dave")
        var writes: [String] = []
        func room(_ visibility: String, inviting invitee: RuleAccount?) async throws -> String {
            var body: JSONValue = ["topic": "t"]
            if let invitee {
                body = body.setting("invite", to: [.string(invitee.userId)])
            }
            let id = try await server.createRoom(alice, body)
            let write = try await server.call(
                .put, "rooms/\(RulePath.segment(id))/state/m.room.history_visibility/",
                body: ["history_visibility": .string(visibility)], as: alice)
            writes.append(write.outcome)
            return id
        }
        func reads(_ id: String, as account: RuleAccount) async throws -> String {
            let state = "rooms/\(RulePath.segment(id))/state"
            let piece = try await server.call(.get, "\(state)/m.room.topic/", as: account)
            let whole = try await server.call(.get, state, as: account)
            let topic = piece.json.field("topic")?.textValue ?? "none"
            return "piece \(piece.status == 200 ? "topic \(topic)" : piece.outcome), whole \(whole.outcome)"
        }
        let open = try await room("world_readable", inviting: nil)
        let invited = try await room("invited", inviting: bob)
        let joined = try await room("joined", inviting: dave)
        let joinedPath = "rooms/\(RulePath.segment(joined))"
        let daveJoins = try await server.call(.post, "\(joinedPath)/join", body: [:], as: dave)
        let daveLeaves = try await server.call(.post, "\(joinedPath)/leave", body: [:], as: dave)
        return [
            "history visibility writes: " + writes.joined(separator: ","),
            "world_readable, stranger: " + (try await reads(open, as: carol)),
            "invited, invitee: " + (try await reads(invited, as: bob)),
            "invited, stranger: " + (try await reads(invited, as: carol)),
            "joined, former member leaves: \(daveJoins.outcome),\(daveLeaves.outcome)",
            "joined, former member: " + (try await reads(joined, as: dave)),
        ]
    }

    /// Bob joins two rooms of Alice's, is invited to a third and takes a `since`; Alice sends nine messages, x1 to x9,
    /// in the first, changes the topic and sends twelve, w1 to w12, in the second, sends r1 in the third, and makes a
    /// fourth room inviting Bob, who joins it before she sends twelve, v1 to v12; Bob leaves all four (rejecting the
    /// invite) and syncs from his `since`.
    static func leaveWindowFacts(on server: some RuleServer) async throws -> [String] {
        let alice = try await server.user("alice")
        let bob = try await server.user("bob")
        let whole = try await server.createRoom(alice, ["invite": [.string(bob.userId)]])
        let capped = try await server.createRoom(alice, ["invite": [.string(bob.userId)]])
        let rejected = try await server.createRoom(alice, ["invite": [.string(bob.userId)]])
        let wholePath = "rooms/\(RulePath.segment(whole))"
        let cappedPath = "rooms/\(RulePath.segment(capped))"
        let rejectedPath = "rooms/\(RulePath.segment(rejected))"
        for path in [wholePath, cappedPath] {
            _ = try await server.call(.post, "\(path)/join", body: [:], as: bob)
        }
        let since = try await server.since(bob)
        for number in 1...9 {
            _ = try await server.call(.put, "\(wholePath)/send/m.room.message/x\(number)", body: ["body": .string("x\(number)")], as: alice)
        }
        _ = try await server.call(.put, "\(cappedPath)/state/m.room.topic/", body: ["topic": "gap"], as: alice)
        for number in 1...12 {
            _ = try await server.call(.put, "\(cappedPath)/send/m.room.message/w\(number)", body: ["body": .string("w\(number)")], as: alice)
        }
        _ = try await server.call(.put, "\(rejectedPath)/send/m.room.message/r1", body: ["body": "r1"], as: alice)
        let made = try await server.createRoom(alice, ["invite": [.string(bob.userId)]])
        let madePath = "rooms/\(RulePath.segment(made))"
        _ = try await server.call(.post, "\(madePath)/join", body: [:], as: bob)
        for number in 1...12 {
            _ = try await server.call(.put, "\(madePath)/send/m.room.message/v\(number)", body: ["body": .string("v\(number)")], as: alice)
        }
        for path in [wholePath, cappedPath, rejectedPath, madePath] {
            _ = try await server.call(.post, "\(path)/leave", body: [:], as: bob)
        }
        let left = try await server.sync(bob, since: since)
        func label(_ event: JSONValue?) -> String {
            if event?.field("type")?.textValue == "m.room.member" {
                let own = event?.field("state_key")?.textValue == bob.userId
                return own && event?.field("content")?.field("membership")?.textValue == "leave" ? "Bob's leave" : "a membership"
            }
            return event?.field("content")?.field("body")?.textValue ?? "none"
        }
        func window(_ room: String) -> String {
            let section = left.json.field("rooms")?.field("leave")?.field(room)
            let events = Self.timeline(left, room: room, section: "leave")
            let state = (section?.field("state")?.field("events")?.arrayElements ?? []).map { event in
                let key = event.field("state_key")?.textValue ?? ""
                let owner = key.isEmpty ? "" : key == alice.userId ? " Alice" : key == bob.userId ? " Bob" : " other"
                return (event.field("type")?.textValue ?? "?") + owner
            }.sorted()
            return "\(events.count) events, limited \(section?.field("timeline")?.field("limited") == true), "
                + "first \(label(events.first)), last \(label(events.last)), "
                + "prev_batch \(section?.field("timeline")?.field("prev_batch")?.textValue != nil); "
                + "state \(state.isEmpty ? "none" : state.joined(separator: ","))"
        }
        return [
            "nine messages and the leave: \(window(whole))", "a topic, twelve messages and the leave: \(window(capped))",
            "a message while invited and the rejection: \(window(rejected))",
            "a room made since, Bob's join, twelve messages and the leave: \(window(made))",
        ]
    }

    /// Bob's long poll from before Alice's send.
    static func longPollFacts(on server: some RuleServer) async throws -> [String] {
        let alice = try await server.user("alice")
        let bob = try await server.user("bob")
        let room = try await server.createRoom(alice, ["invite": [.string(bob.userId)]])
        _ = try await server.call(.post, "rooms/\(RulePath.segment(room))/join", body: [:], as: bob)
        let since = try await server.since(bob)
        let earlierSyncs = server.syncsReceived()
        let poll = Task { try await server.call(.get, "sync", query: ["since": since, "timeout": "8000"], body: nil, as: bob) }
        await server.awaitSync(count: earlierSyncs + 1)
        let sent = try await server.call(.put, "rooms/\(RulePath.segment(room))/send/m.room.message/p1", body: ["body": "x"], as: alice)
        server.endHeldRequests()
        let answer = try? await poll.value
        let ids = answer.map { Self.timeline($0, room: room, section: "join") }?.compactMap { $0.field("event_id")?.textValue }
        return ["poll answered with the event: \(ids?.contains(sent.json.field("event_id")?.textValue ?? "-") == true)"]
    }

    /// Ten messages from Alice's peer to Bob's, rotating before the sixth; Bob syncs after the fifth and the tenth.
    static func peerFacts(on server: some RuleServer) async throws -> [String] {
        let aliceAccount = try await server.user("alice")
        let bobAccount = try await server.user("bob")
        let alice = try InProcessPeer(connection: server.connection(for: aliceAccount), credentials: try Self.credentials(aliceAccount))
        let bob = try InProcessPeer(connection: server.connection(for: bobAccount), credentials: try Self.credentials(bobAccount))
        try await alice.uploadKeys(oneTimeKeys: 3)
        try await bob.uploadKeys(oneTimeKeys: 3)
        let room = try await alice.createRoom(inviting: [bob.userId])
        try await bob.sync()
        try await bob.join(room)
        try await bob.sync()
        try await alice.sync()
        for number in 1...10 {
            if number == 6 {
                await alice.rotate(room)
            }
            try await alice.send(text: "m\(number)", in: room)
            if number == 5 || number == 10 {
                try await bob.sync()
            }
        }
        let bodies = await bob.messages(in: room).filter {
            if case .decrypted = $0.outcome { true } else { false }
        }.compactMap(\.body)
        let received = await bob.counts
        let sent = await alice.counts
        return [
            "bodies: " + bodies.joined(separator: ","),
            "receiver: decrypted \(received.decrypted), failures \(received.decryptionFailures), room keys \(received.roomKeysReceived), "
                + "olm sessions \(received.olmSessionsCreated), waiting \(received.waiting)",
            "sender: megolm sessions \(sent.megolmSessionsCreated), room keys sent \(sent.roomKeysSent), olm sessions \(sent.olmSessionsCreated), "
                + "one-time keys claimed \(sent.oneTimeKeysClaimed), rejected devices \(sent.rejectedDevices)",
        ]
    }

    /// Alice's peer requests verification of Bob's and starts SAS once he is ready; both confirm. Then she sends two
    /// messages into their encrypted room holding the key back, Bob syncs, she shares the key and Bob syncs again.
    static func peerSasFacts(on server: some RuleServer) async throws -> [String] {
        let aliceAccount = try await server.user("alice")
        let bobAccount = try await server.user("bob")
        let alice = try InProcessPeer(connection: server.connection(for: aliceAccount), credentials: try Self.credentials(aliceAccount))
        let bob = try InProcessPeer(connection: server.connection(for: bobAccount), credentials: try Self.credentials(bobAccount))
        try await alice.uploadKeys(oneTimeKeys: 3)
        try await bob.uploadKeys(oneTimeKeys: 3)
        let room = try await alice.createRoom(inviting: [bob.userId])
        try await bob.sync()
        try await bob.join(room)
        try await bob.sync()
        try await alice.sync()
        let id = try await alice.requestVerification(of: bob.userId, device: bob.deviceId, at: ServerInstant(milliseconds: 1_700_000_000_000))
        try await bob.sync()
        try await bob.acceptVerification(id)
        try await alice.sync()
        try await alice.startSas(id)
        for peer in [bob, alice, bob, alice] {
            try await peer.sync()
        }
        let aliceCodes = await alice.verification(id)?.phase
        let bobCodes = await bob.verification(id)?.phase
        try await alice.confirmSas(id)
        try await bob.confirmSas(id)
        for peer in [alice, bob, alice] {
            try await peer.sync()
        }
        try await alice.send(text: "held 1", in: room, roomKey: .held)
        try await alice.send(text: "held 2", in: room, roomKey: .held)
        try await bob.sync()
        let before = await bob.counts
        let shared = try await alice.shareHeldRoomKeys(in: room)
        try await bob.sync()
        let after = await bob.counts
        let counts = [await alice.counts, after]
        let aliceVerified = await alice.verification(id)?.phase == .verified(PeerSasVerified(deviceKey: bob.signingKey, masterKey: nil))
        let bobVerified = await bob.verification(id)?.phase == .verified(PeerSasVerified(deviceKey: alice.signingKey, masterKey: nil))
        let codesMatch = { () -> Bool in
            guard case .comparing(let codes) = aliceCodes, codes.decimals != nil, codes.emoji != nil else {
                return false
            }
            return bobCodes == .comparing(codes)
        }()
        return [
            "alice verified bob's device key: \(aliceVerified)", "bob verified alice's device key: \(bobVerified)", "codes match: \(codesMatch)",
            "verification messages: sent \(counts[0].verificationSent) and \(counts[1].verificationSent), handled "
                + "\(counts[0].verificationReceived) and \(counts[1].verificationReceived), ignored \(counts[0].verificationIgnored) and "
                + "\(counts[1].verificationIgnored)",
            "held: decrypted \(before.decrypted) and waiting \(before.waiting) before the share, \(shared) payload shared, decrypted "
                + "\(after.decrypted &- before.decrypted) and waiting \(after.waiting) after it",
        ]
    }

    // MARK: Reading answers

    /// The timeline events of `room` in the `section` (`join`, `leave`) of a sync answer.
    static func timeline(_ sync: RuleAnswer, room: String, section: String) -> [JSONValue] {
        sync.json.field("rooms")?.field(section)?.field(room)?.field("timeline")?.field("events")?.arrayElements ?? []
    }

    /// The `{"messages": {user: {device: content}}}` body of a to-device request.
    static func toDevice(to account: RuleAccount, device: String, content: JSONValue) -> JSONValue {
        [
            "messages": .object(
                JSONObject(members: [
                    .init(key: JSONKey(account.userId), value: .object(JSONObject(members: [.init(key: JSONKey(device), value: content)])))
                ]))
        ]
    }

    /// The canonical JSON of `value`, `none` when absent.
    static func canonical(_ value: JSONValue?) -> String {
        guard let value, let bytes = try? CanonicalJSON.encode(value) else {
            return "none"
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// The sorted member names of an object.
    static func keys(_ value: JSONValue) -> String {
        (value.objectMembers ?? []).map(\.key.rawValue).sorted().joined(separator: ",")
    }

    /// The types of an `account_data`-shaped section, `none` when it is absent or empty.
    static func types(_ section: JSONValue?) -> String {
        let types = section?.field("events")?.arrayElements?.compactMap { $0.field("type")?.textValue } ?? []
        return types.isEmpty ? "none" : types.joined(separator: ",")
    }

    /// The stages of a challenge's flows.
    static func stages(_ answer: RuleAnswer) -> String {
        (answer.json.field("flows")?.arrayElements ?? []).map { flow in
            (flow.field("stages")?.arrayElements ?? []).compactMap(\.textValue).joined(separator: "+")
        }.joined(separator: "|")
    }

    /// Peer credentials of a rule account.
    static func credentials(_ account: RuleAccount) throws -> PeerCredentials {
        PeerCredentials(
            userId: try UserId(account.userId), deviceId: try DeviceId(account.deviceId), accessToken: AccessToken(account.token))
    }
}
