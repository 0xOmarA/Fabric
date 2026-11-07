import FabricAPI
import FabricCore
import FabricJSON
import FabricTestServer
import FabricTestTime
import Foundation
import Testing

/// `ServerModel`: the stateful routes' own mechanics that a single request to tuwunel cannot show (FakeServerModelInteropTests
/// checks each rule against tuwunel): parked long polls answered by the write that concerns them, to-device queues
/// dropped on acknowledgement, the timeline window at a configured limit, the strict guest gate, the emulated guest
/// upgrades and request-sender callers.
struct ServerModelTests {
    /// Bob's and Carol's long polls are parked; Alice's message in the room Bob shares with her answers Bob's poll at
    /// once with the message, from the send's route, while Carol's poll stays parked.
    @Test func parkedLongPollIsAnsweredByTheSendThatConcernsItsDevice() async throws {
        // Arrange
        let time = ManualTimeSource()
        let world = try await ModelWorld.make(time: time)
        let carol = ModelClient(server: world.server, account: try world.model.registerUser("carol"))
        let bobSince = try await world.bob.since()
        let carolSince = try await carol.since()
        let bobPoll = time.activity.root("bob") { await world.bob.call(.get, "sync", query: ["since": bobSince, "timeout": "30000"]) }
        let carolPoll = time.activity.root("carol") {
            await carol.call(.get, "sync", query: ["since": carolSince, "timeout": "30000"])
        }
        _ = await world.server.awaitRequest(.sync, count: 4)
        await time.settle()

        // Act
        let sent = await world.alice.call(.put, "rooms/\(world.roomPath)/send/m.room.message/t1", body: ["body": "hi"])
        let polls = world.server.exchanges(matching: .sync).filter {
            $0.request.query.contains(QueryItem(name: "timeout", value: "30000"))
        }
        let bobPollAtSend = polls.first { $0.request.caller == .bearer(world.bobAccount.accessToken) }?.disposition
        let carolPollAtSend = polls.first { $0.request.caller == carol.account.map { .bearer($0.accessToken) } }?.disposition
        world.server.shutDown()
        let answer = await bobPoll.value
        let carolAnswer = await carolPoll.value

        // Assert
        #expect(sent.status == 200)
        #expect(bobPollAtSend == .answered(status: 200, by: .route("model.rooms")))
        #expect(carolPollAtSend == .parked)
        let events = answer.json?.field("rooms")?.field("join")?.field(world.room)?.field("timeline")?.field("events")
        #expect(events?.arrayElements?.map { $0.field("event_id")?.textValue } == [sent.json?.field("event_id")?.textValue])
        #expect(carolAnswer.status == 0)
    }

    /// A to-device message sent twice under one transaction ID is queued once; a `/sync` from before it delivers it, a
    /// second `/sync` from the same position delivers it again, and the first `/sync` from a later position drops it.
    @Test func toDeviceMessageIsQueuedOnceAndDroppedWhenALaterPositionIsSynced() async throws {
        // Arrange
        let world = try await ModelWorld.make(time: ManualTimeSource())
        let since = try await world.bob.since()
        let bob = world.bobAccount
        let body: JSONValue = [
            "messages": .object(
                JSONObject(members: [
                    JSONObject.Member(
                        key: JSONKey(bob.userId.rawValue),
                        value: .object(JSONObject(members: [JSONObject.Member(key: JSONKey(bob.deviceId.rawValue), value: ["n": 1])])))
                ]))
        ]

        // Act
        _ = await world.alice.call(.put, "sendToDevice/m.test/tx1", body: body)
        _ = await world.alice.call(.put, "sendToDevice/m.test/tx1", body: body)
        let queued = world.model.queuedToDevice(for: bob)
        let first = await world.bob.call(.get, "sync", query: ["since": since, "timeout": "0"])
        let again = await world.bob.call(.get, "sync", query: ["since": since, "timeout": "0"])
        let next = first.json?.field("next_batch")?.textValue ?? ""
        let later = await world.bob.call(.get, "sync", query: ["since": next, "timeout": "0"])

        // Assert
        #expect(queued == 1)
        #expect(first.json?.field("to_device")?.field("events")?.arrayElements?.count == 1)
        #expect(again.json?.field("to_device")?.field("events")?.arrayElements?.count == 1)
        #expect(later.json?.field("to_device") == nil)
        #expect(world.model.queuedToDevice(for: bob) == 0)
    }

    /// With a timeline limit of three, Bob's incremental `/sync` over exactly three new messages gives all three, not
    /// `limited` and without state; over a topic change and three more it gives only the three messages, `limited`,
    /// with the topic the skipped gap changed, and its `prev_batch` stands right before them: a `/sync` from it gives
    /// the same three, whole.
    @Test func incrementalWindowIsWholeUpToTheLimitAndBeyondItTheLastEventsWithTheGapsState() async throws {
        // Arrange
        let world = try await ModelWorld.make(time: ManualTimeSource(), timelineLimit: 3)
        let since = try await world.bob.since()
        for number in 1...3 {
            _ = await world.alice.call(.put, "rooms/\(world.roomPath)/send/m.room.message/a\(number)", body: ["body": .string("a\(number)")])
        }

        // Act
        let whole = await world.bob.call(.get, "sync", query: ["since": since, "timeout": "0"])
        _ = await world.alice.call(.put, "rooms/\(world.roomPath)/state/m.room.topic/", body: ["topic": "gap"])
        for number in 4...6 {
            _ = await world.alice.call(.put, "rooms/\(world.roomPath)/send/m.room.message/a\(number)", body: ["body": .string("a\(number)")])
        }
        let capped = await world.bob.call(.get, "sync", query: ["since": whole.nextBatch, "timeout": "0"])
        let fromPrevBatch = await world.bob.call(
            .get, "sync", query: ["since": capped.section(world.room)?.field("timeline")?.field("prev_batch")?.textValue ?? "", "timeout": "0"])

        // Assert
        #expect(whole.window(world.room) == "a1,a2,a3; limited false; state none")
        #expect(capped.window(world.room) == "a4,a5,a6; limited true; state m.room.topic")
        #expect(fromPrevBatch.window(world.room) == "a4,a5,a6; limited false; state none")
    }

    /// With a timeline limit of three, Alice sends six messages after Bob's `since`: his capped window holds the last
    /// three, and paging back from its `prev_batch` two at a time gives the third and second, then the first and Bob's
    /// join, each page newest first with an `end` the next page begins from, the page that reaches the room's
    /// creation too, and only the empty page past it has none; a page forwards from Bob's `since` gives the first two,
    /// oldest first.
    @Test func messagesPageBackFromAPrevBatchNewestFirstUntilTheRoomsStart() async throws {
        // Arrange
        let world = try await ModelWorld.make(time: ManualTimeSource(), timelineLimit: 3)
        let since = try await world.bob.since()
        for number in 1...6 {
            _ = await world.alice.call(.put, "rooms/\(world.roomPath)/send/m.room.message/a\(number)", body: ["body": .string("a\(number)")])
        }
        let capped = await world.bob.call(.get, "sync", query: ["since": since, "timeout": "0"])
        let prevBatch = capped.section(world.room)?.field("timeline")?.field("prev_batch")?.textValue ?? ""

        // Act
        let first = await world.bob.call(.get, "rooms/\(world.roomPath)/messages", query: ["from": prevBatch, "dir": "b", "limit": "2"])
        let second = await world.bob.call(
            .get, "rooms/\(world.roomPath)/messages", query: ["from": first.json?.field("end")?.textValue ?? "", "dir": "b", "limit": "2"])
        let whole = await world.bob.call(.get, "rooms/\(world.roomPath)/messages", query: ["from": prevBatch, "dir": "b", "limit": "100"])
        let past = await world.bob.call(
            .get, "rooms/\(world.roomPath)/messages", query: ["from": whole.json?.field("end")?.textValue ?? "", "dir": "b", "limit": "100"])
        let forwards = await world.bob.call(.get, "rooms/\(world.roomPath)/messages", query: ["from": since, "dir": "f", "limit": "2"])

        // Assert
        #expect(first.bodies == ["a3", "a2"])
        #expect(first.json?.field("start")?.textValue == prevBatch)
        #expect(first.json?.field("end") != nil)
        #expect(second.bodies == ["a1", "-"])
        #expect(whole.bodies.prefix(3) == ["a3", "a2", "a1"])
        #expect(whole.json?.field("chunk")?.arrayElements?.last?.field("type")?.textValue == "m.room.create")
        #expect(whole.json?.field("end") != nil)
        #expect(past.bodies.isEmpty)
        #expect(past.json?.field("end") == nil)
        #expect(forwards.bodies == ["a1", "a2"])
    }

    /// Bob's other device reads Alice's second message: the next incremental `/sync` of Alice and of Bob from before it
    /// gives the room's `m.receipt` with Bob's `m.read` at that event and an empty timeline; a later read of the
    /// third message replaces it, so a `/sync` from before both gives only the newer one; a private receipt reaches
    /// Bob's own `/sync` only; a receipt of an event the room does not hold is answered, as tuwunel answers it.
    @Test func readReceiptReachesTheNextSyncOfEveryMemberAndAPrivateOneItsOwnUserOnly() async throws {
        // Arrange
        let world = try await ModelWorld.make(time: ManualTimeSource())
        var events: [String] = []
        for number in 1...3 {
            let sent = await world.alice.call(.put, "rooms/\(world.roomPath)/send/m.room.message/r\(number)", body: ["body": .string("r\(number)")])
            events.append(sent.json?.field("event_id")?.textValue ?? "")
        }
        let aliceSince = try await world.alice.since()
        let bobSince = try await world.bob.since()
        let elsewhere = ModelClient(server: world.server, account: try world.model.addDevice(for: world.bobAccount))
        let bob = world.bobAccount.userId.rawValue

        // Act
        let read = await elsewhere.call(.post, "rooms/\(world.roomPath)/receipt/m.read/\(events[1])", body: [:])
        let aliceSees = await world.alice.call(.get, "sync", query: ["since": aliceSince, "timeout": "0"])
        _ = await elsewhere.call(.post, "rooms/\(world.roomPath)/receipt/m.read/\(events[2])", body: [:])
        let bobSees = await world.bob.call(.get, "sync", query: ["since": bobSince, "timeout": "0"])
        let privateSince = bobSees.nextBatch
        _ = await elsewhere.call(.post, "rooms/\(world.roomPath)/receipt/m.read.private/\(events[2])", body: [:])
        let bobPrivate = await world.bob.call(.get, "sync", query: ["since": privateSince, "timeout": "0"])
        let alicePrivate = await world.alice.call(.get, "sync", query: ["since": aliceSees.nextBatch, "timeout": "0"])
        let unknown = await elsewhere.call(.post, "rooms/\(world.roomPath)/receipt/m.read/%24nope", body: [:])

        // Assert
        #expect(read.status == 200)
        #expect(aliceSees.receipts(world.room) == ["\(events[1]) m.read \(bob)"])
        #expect(aliceSees.window(world.room) == "; limited false; state none")
        #expect(bobSees.receipts(world.room) == ["\(events[2]) m.read \(bob)"])
        #expect(bobPrivate.receipts(world.room) == ["\(events[2]) m.read.private \(bob)"])
        #expect(alicePrivate.receipts(world.room) == ["\(events[2]) m.read \(bob)"])
        #expect(unknown.status == 200)
    }

    /// Bob's other device reads Alice's first message in the main timeline and her second in the thread of the first
    /// (a body with `thread_id`): the next `/sync` of Alice gives both, the threaded one with its `thread_id`; a later
    /// threaded read of the third message replaces only the threaded one, so the unthreaded receipt stays where it was.
    @Test func threadedReceiptIsKeptApartFromTheUnthreadedOneAndCarriesItsThread() async throws {
        // Arrange
        let world = try await ModelWorld.make(time: ManualTimeSource())
        var events: [String] = []
        for number in 1...3 {
            let sent = await world.alice.call(.put, "rooms/\(world.roomPath)/send/m.room.message/t\(number)", body: ["body": .string("t\(number)")])
            events.append(sent.json?.field("event_id")?.textValue ?? "")
        }
        let aliceSince = try await world.alice.since()
        let elsewhere = ModelClient(server: world.server, account: try world.model.addDevice(for: world.bobAccount))
        let bob = world.bobAccount.userId.rawValue
        let thread: JSONValue = ["thread_id": .string(events[0])]

        // Act
        _ = await elsewhere.call(.post, "rooms/\(world.roomPath)/receipt/m.read/\(events[0])", body: [:])
        _ = await elsewhere.call(.post, "rooms/\(world.roomPath)/receipt/m.read/\(events[1])", body: thread)
        let both = await world.alice.call(.get, "sync", query: ["since": aliceSince, "timeout": "0"])
        _ = await elsewhere.call(.post, "rooms/\(world.roomPath)/receipt/m.read/\(events[2])", body: thread)
        let replaced = await world.alice.call(.get, "sync", query: ["since": aliceSince, "timeout": "0"])

        // Assert
        #expect(both.threadedReceipts(world.room) == ["\(events[0]) m.read \(bob) -", "\(events[1]) m.read \(bob) \(events[0])"])
        #expect(replaced.threadedReceipts(world.room) == ["\(events[0]) m.read \(bob) -", "\(events[2]) m.read \(bob) \(events[0])"])
    }

    /// An event the test appends with content that is not an object reaches Bob's next `/sync` as stored, after
    /// Alice's message and with its own event ID; appending to a room the model does not hold stores nothing.
    @Test func appendedMalformedEventReachesTheNextSyncAsStored() async throws {
        // Arrange
        let world = try await ModelWorld.make(time: ManualTimeSource())
        let since = try await world.bob.since()
        let sent = await world.alice.call(.put, "rooms/\(world.roomPath)/send/m.room.message/t1", body: ["body": "good"])
        let alice = try #require(world.alice.account).userId

        // Act
        let appended = world.model.appendEvent(type: "m.room.message", content: "not an object", from: alice, in: try RoomId(world.room))
        let elsewhere = world.model.appendEvent(type: "m.room.message", content: "not an object", from: alice, in: try RoomId("!absent:elsewhere.test"))
        let answer = await world.bob.call(.get, "sync", query: ["since": since, "timeout": "0"])
        let events = answer.json?.field("rooms")?.field("join")?.field(world.room)?.field("timeline")?.field("events")?.arrayElements ?? []

        // Assert
        #expect(events.map { $0.field("event_id")?.textValue } == [sent.json?.field("event_id")?.textValue, appended?.rawValue])
        #expect(events.last?.field("content") == "not an object")
        #expect(events.last?.field("sender")?.textValue == alice.rawValue)
        #expect(elsewhere == nil)
    }

    /// An initial `/sync` of Bob with an inline filter listing one of his two rooms gives that room alone; without
    /// one, both.
    @Test func inlineRoomFilterGivesOnlyTheListedRooms() async throws {
        // Arrange
        let world = try await ModelWorld.make(time: ManualTimeSource())
        let created = await world.bob.call(.post, "createRoom", body: [:])
        let other = try #require(created.json?.field("room_id")?.textValue)
        let filter = String(decoding: JSONValue.object(JSONObject(members: [JSONObject.Member(key: "room", value: ["rooms": [.string(other)]])])).encoded(), as: UTF8.self)

        // Act
        let whole = await world.bob.call(.get, "sync", query: ["timeout": "0"])
        let filtered = await world.bob.call(.get, "sync", query: ["timeout": "0", "filter": filter])

        // Assert
        #expect(Set(whole.json?.field("rooms")?.field("join")?.objectMembers?.map(\.key.rawValue) ?? []) == [world.room, other])
        #expect(filtered.json?.field("rooms")?.field("join")?.objectMembers?.map(\.key.rawValue) == [other])
    }

    /// With a timeline limit of three, Bob leaves two rooms after his `since`: one where Alice sent two messages, whose
    /// leave section gives both and the leave, not `limited` and without state, and one where she changed the topic and
    /// sent two messages, whose section gives only the last three events up to the leave, `limited`, with the topic the
    /// skipped gap changed.
    @Test func leaveWindowIsWholeUpToTheLimitAndBeyondItTheLastEventsUpToTheLeave() async throws {
        // Arrange
        let world = try await ModelWorld.make(time: ManualTimeSource(), timelineLimit: 3)
        let created = await world.alice.call(.post, "createRoom", body: ["invite": [.string(world.bobAccount.userId.rawValue)]])
        let other = try #require(created.json?.field("room_id")?.textValue)
        let otherPath = other.replacingOccurrences(of: "!", with: "%21").replacingOccurrences(of: ":", with: "%3A")
        _ = await world.bob.call(.post, "rooms/\(otherPath)/join", body: [:])
        let since = try await world.bob.since()
        for number in 1...2 {
            _ = await world.alice.call(.put, "rooms/\(world.roomPath)/send/m.room.message/a\(number)", body: ["body": .string("a\(number)")])
        }
        _ = await world.alice.call(.put, "rooms/\(otherPath)/state/m.room.topic/", body: ["topic": "gap"])
        for number in 1...2 {
            _ = await world.alice.call(.put, "rooms/\(otherPath)/send/m.room.message/b\(number)", body: ["body": .string("b\(number)")])
        }

        // Act
        _ = await world.bob.call(.post, "rooms/\(world.roomPath)/leave", body: [:])
        _ = await world.bob.call(.post, "rooms/\(otherPath)/leave", body: [:])
        let left = await world.bob.call(.get, "sync", query: ["since": since, "timeout": "0"])

        // Assert
        #expect(left.leftWindow(world.room) == "a1,a2,-; limited false; state none")
        #expect(left.leftWindow(other) == "b1,b2,-; limited true; state m.room.topic")
    }

    /// A room created with `is_direct: true` invites Bob by a member event carrying `is_direct: true`, which Bob's next
    /// `/sync` shows in the room's invite state; a room created without it invites him by one without the field.
    @Test func aDirectChatsInviteCarriesIsDirectAndAnotherRoomsInviteDoesNot() async throws {
        // Arrange
        let world = try await ModelWorld.make(time: ManualTimeSource())
        let since = try await world.bob.since()
        let bob = JSONValue.string(world.bobAccount.userId.rawValue)

        // Act
        let direct = await world.alice.call(.post, "createRoom", body: ["invite": [bob], "is_direct": true, "preset": "trusted_private_chat"])
        let plain = await world.alice.call(.post, "createRoom", body: ["invite": [bob]])
        let invited = await world.bob.call(.get, "sync", query: ["since": since, "timeout": "0"])
        let directRoom = try #require(direct.json?.field("room_id")?.textValue)
        let plainRoom = try #require(plain.json?.field("room_id")?.textValue)

        // Assert
        #expect(invited.inviteMemberContent(directRoom, of: world.bobAccount.userId.rawValue)?.field("is_direct") == .bool(true))
        #expect(invited.inviteMemberContent(plainRoom, of: world.bobAccount.userId.rawValue)?.field("membership")?.textValue == "invite")
        #expect(invited.inviteMemberContent(plainRoom, of: world.bobAccount.userId.rawValue)?.field("is_direct") == nil)
    }

    /// Under the strict gate a guest's `POST /createRoom` is refused 403 `M_GUEST_ACCESS_FORBIDDEN` and counted, its
    /// `GET /sync` (listed) is served, and a full user's `POST /createRoom` is served.
    @Test func strictGuestGateRefusesAnUnlistedOperationOfAGuestOnly() async throws {
        // Arrange
        let world = try await ModelWorld.make(time: ManualTimeSource())
        let oracle = try GuestAccessOracle(specRoot: SpecFixtures.specDirectory())
        world.model.setGuestGate(.strict(oracle, advertising: SpecVersion(major: 1, minor: 12)))
        let guest = ModelClient(server: world.server, account: try world.model.registerGuest())

        // Act
        let refused = await guest.call(.post, "createRoom", body: [:])
        let synced = await guest.call(.get, "sync", query: ["timeout": "0"])
        let full = await world.alice.call(.post, "createRoom", body: [:])

        // Assert
        #expect(refused.status == 403)
        #expect(refused.json?.field("errcode")?.textValue == "M_GUEST_ACCESS_FORBIDDEN")
        #expect(synced.status == 200)
        #expect(full.status == 200)
        #expect(world.model.guestRequestsRefused == 1)
    }

    /// An emulated in-place upgrade whose old token is revoked at the answer: a registration-token challenge first,
    /// then the guest's own user and device under a new token; the old token is answered 401 `M_UNKNOWN_TOKEN` and the
    /// new one acts as a full user.
    @Test func inPlaceUpgradeRevokedAtAnswerMakesTheGuestFullUnderANewToken() async throws {
        // Arrange
        let world = try await ModelWorld.make(time: ManualTimeSource())
        world.model.setGuestUpgrade(.inPlace(.revokedAtAnswer))
        let guestAccount = try world.model.registerGuest()
        let guest = ModelClient(server: world.server, account: guestAccount)
        let guestToken = try #require(guest.tokenText())
        let anonymous = ModelClient(server: world.server, account: nil)
        let request: JSONValue = ["password": "pw", "guest_access_token": .string(guestToken)]

        // Act
        let challenge = await anonymous.call(.post, "register", body: request)
        let session = challenge.json?.field("session")?.textValue ?? ""
        let answer = await anonymous.call(
            .post, "register",
            body: request.setting(
                "auth", to: ["type": "m.login.registration_token", "token": "model-registration-token", "session": .string(session)]))
        let oldWhoami = await guest.call(.get, "account/whoami")
        let upgraded = try #require(world.model.current(guestAccount))
        let newWhoami = await ModelClient(server: world.server, account: upgraded).call(.get, "account/whoami")

        // Assert
        #expect(challenge.status == 401)
        #expect(challenge.json?.field("flows") == [["stages": ["m.login.registration_token"]]])
        #expect(answer.status == 200)
        #expect(answer.json?.field("user_id")?.textValue == guestAccount.userId.rawValue)
        #expect(answer.json?.field("device_id")?.textValue == guestAccount.deviceId.rawValue)
        #expect(answer.json?.field("access_token")?.textValue != guestToken)
        #expect(oldWhoami.status == 401)
        #expect(oldWhoami.json?.field("errcode")?.textValue == "M_UNKNOWN_TOKEN")
        #expect(newWhoami.status == 200)
        #expect(newWhoami.json?.field("is_guest") == nil)
        #expect(upgraded.kind == .full)
    }

    /// An emulated upgrade whose old token is revoked before the answer: when the stage arrives, the guest's parked long
    /// poll is answered 401 at once and the upgrade's answer is held; releasing it delivers the new token.
    @Test func upgradeRevokedBeforeAnswerRejectsTheLongPollThenReleasesTheHeldAnswer() async throws {
        // Arrange
        let time = ManualTimeSource()
        let world = try await ModelWorld.make(time: time)
        world.model.setGuestUpgrade(.inPlace(.revokedBeforeAnswer))
        let guestAccount = try world.model.registerGuest()
        let guest = ModelClient(server: world.server, account: guestAccount)
        let guestToken = try #require(guest.tokenText())
        let since = try await guest.since()
        let poll = time.activity.root("guest") { await guest.call(.get, "sync", query: ["since": since, "timeout": "30000"]) }
        _ = await world.server.awaitRequest(.sync, count: 2)
        let anonymous = ModelClient(server: world.server, account: nil)
        let request: JSONValue = ["password": "pw", "guest_access_token": .string(guestToken)]
        let challenge = await anonymous.call(.post, "register", body: request)
        let session = challenge.json?.field("session")?.textValue ?? ""
        let stage = request.setting(
            "auth", to: ["type": "m.login.registration_token", "token": "model-registration-token", "session": .string(session)])
        let upgrade = time.activity.root("upgrade") { await anonymous.call(.post, "register", body: stage) }
        _ = await world.server.awaitRequest(ModelClient.register, count: 2)
        await time.settle()

        // Act
        let pollAtStage = world.server.exchanges(matching: .sync).last?.disposition
        let heldWhileParked = world.server.parked.map(\.request.path)
        let released = world.model.releaseHeldUpgrade()
        let answer = await upgrade.value
        world.server.shutDown()
        let rejected = await poll.value

        // Assert
        #expect(pollAtStage == .answered(status: 401, by: .route("model.register")))
        #expect(rejected.status == 401)
        #expect(heldWhileParked == ["/_matrix/client/v3/register"])
        #expect(released)
        #expect(answer.status == 200)
        #expect(answer.json?.field("access_token")?.textValue != guestToken)
        #expect(world.server.exchanges(matching: ModelClient.register).last?.disposition == .answered(status: 200, by: .stimulus))
    }

    /// An emulated upgrade whose old token is kept with its answer held: the server performs the upgrade at the stage
    /// and parks the answer, the old token goes on answering `whoami` as the full user while it is held, and releasing
    /// it delivers the old token itself.
    @Test func upgradeKeptWithItsAnswerHeldMakesTheGuestFullBeforeTheAnswerArrives() async throws {
        // Arrange
        let time = ManualTimeSource()
        let world = try await ModelWorld.make(time: time)
        world.model.setGuestUpgrade(.inPlace(.keptAnswerHeld))
        let guestAccount = try world.model.registerGuest()
        let guest = ModelClient(server: world.server, account: guestAccount)
        let guestToken = try #require(guest.tokenText())
        let anonymous = ModelClient(server: world.server, account: nil)
        let request: JSONValue = ["password": "pw", "guest_access_token": .string(guestToken)]
        let challenge = await anonymous.call(.post, "register", body: request)
        let session = challenge.json?.field("session")?.textValue ?? ""
        let stage = request.setting(
            "auth", to: ["type": "m.login.registration_token", "token": "model-registration-token", "session": .string(session)])
        let upgrade = time.activity.root("upgrade") { await anonymous.call(.post, "register", body: stage) }
        _ = await world.server.awaitRequest(ModelClient.register, count: 2)
        await time.settle()

        // Act
        let heldWhileParked = world.server.parked.map(\.request.path)
        let whoamiWhileHeld = await guest.call(.get, "account/whoami")
        let released = world.model.releaseHeldUpgrade()
        let answer = await upgrade.value

        // Assert
        #expect(heldWhileParked == ["/_matrix/client/v3/register"])
        #expect(whoamiWhileHeld.status == 200)
        #expect(whoamiWhileHeld.json?.field("is_guest") == nil)
        #expect(whoamiWhileHeld.json?.field("device_id")?.textValue == guestAccount.deviceId.rawValue)
        #expect(released)
        #expect(answer.status == 200)
        #expect(answer.json?.field("access_token")?.textValue == guestToken)
        #expect(world.model.current(guestAccount)?.kind == .full)
    }

    /// tuwunel's behaviour, the default: an upgrade naming the guest's own localpart is refused 400 `M_USER_IN_USE`
    /// before any stage, and one naming another user registers that user through the normal stage while the guest
    /// stays a guest.
    @Test func defaultUpgradeRefusesTheGuestsOwnNameAndRegistersAnotherSeparately() async throws {
        // Arrange
        let world = try await ModelWorld.make(time: ManualTimeSource())
        let guestAccount = try world.model.registerGuest()
        let guest = ModelClient(server: world.server, account: guestAccount)
        let guestToken = try #require(guest.tokenText())
        let localpart = String(guestAccount.userId.rawValue.dropFirst().prefix { $0 != ":" })
        let anonymous = ModelClient(server: world.server, account: nil)

        // Act
        let own = await anonymous.call(
            .post, "register", body: ["username": .string(localpart), "password": "pw", "guest_access_token": .string(guestToken)])
        let other: JSONValue = ["username": "someone", "password": "pw", "guest_access_token": .string(guestToken)]
        let challenge = await anonymous.call(.post, "register", body: other)
        let session = challenge.json?.field("session")?.textValue ?? ""
        let registered = await anonymous.call(
            .post, "register",
            body: other.setting(
                "auth", to: ["type": "m.login.registration_token", "token": "model-registration-token", "session": .string(session)]))
        let whoami = await guest.call(.get, "account/whoami")

        // Assert
        #expect(own.status == 400)
        #expect(own.json?.field("errcode")?.textValue == "M_USER_IN_USE")
        #expect(challenge.status == 401)
        #expect(registered.json?.field("user_id")?.textValue == "@someone:example.org")
        #expect(whoami.json?.field("is_guest") == true)
    }

    /// A component's `RequestSender` call, bound to an account by its account key, acts as that account.
    @Test func boundRequestSenderCallerActsAsItsAccount() async throws {
        // Arrange
        let time = ManualTimeSource()
        let world = try await ModelWorld.make(time: time)
        let key = try AccountKey("0123456789abcdef0123456789abcdef")
        world.model.bind(key, to: world.bobAccount)
        let sender = world.server.sender(time: time.timeSource)

        // Act
        let owner = try await sender.send(GetTokenOwner(), scope: .account(key), options: SendOptions(trace: .random()))

        // Assert
        #expect(owner.value.userId == world.bobAccount.userId)
    }
}

extension ServerModelTests {
    /// Bob published a master key; Alice's long poll is parked. `resetIdentity` publishes Bob's new keys: Alice's poll
    /// is answered at once with Bob in `device_lists.changed`, her key query gives the new master and self-signing
    /// keys and no user-signing key, Bob's own gives the new user-signing key too, and Bob uploading the new master key
    /// again is accepted while the old one now asks for the password stage.
    @Test func anIdentityResetPublishesTheNewKeysAndIsADeviceListChangeOfItsUser() async throws {
        // Arrange
        let time = ManualTimeSource()
        let world = try await ModelWorld.make(time: time)
        let bob = world.bobAccount.userId.rawValue
        let old = Self.identity(of: bob, master: "old-master", selfSigning: "old-self", userSigning: "old-user")
        let new = Self.identity(of: bob, master: "new-master", selfSigning: "new-self", userSigning: "new-user")
        _ = await world.bob.call(.post, "keys/device_signing/upload", body: old)
        let since = try await world.alice.since()
        let poll = time.activity.root("alice") { await world.alice.call(.get, "sync", query: ["since": since, "timeout": "30000"]) }
        _ = await world.server.awaitRequest(.sync, count: 2)
        await time.settle()

        // Act
        world.model.resetIdentity(of: world.bobAccount.userId, publishing: new)
        let answered = await poll.value
        let aliceQuery = await world.alice.call(.post, "keys/query", body: ["device_keys": .members([ModelMember(bob, [])])])
        let bobQuery = await world.bob.call(.post, "keys/query", body: ["device_keys": .members([ModelMember(bob, [])])])
        let sameAgain = await world.bob.call(.post, "keys/device_signing/upload", body: new)
        let oldAgain = await world.bob.call(.post, "keys/device_signing/upload", body: old)
        world.server.shutDown()

        // Assert
        #expect(answered.json?.field("device_lists")?.field("changed") == [.string(bob)])
        #expect(aliceQuery.json?.field("master_keys")?.field(bob) == new.field("master_key"))
        #expect(aliceQuery.json?.field("self_signing_keys")?.field(bob) == new.field("self_signing_key"))
        #expect(aliceQuery.json?.field("user_signing_keys") == nil)
        #expect(bobQuery.json?.field("user_signing_keys")?.field(bob) == new.field("user_signing_key"))
        #expect(sameAgain.status == 200)
        #expect(oldAgain.status == 401)
    }

    /// A `device_signing/upload` body of `user`'s three keys, each one Ed25519 key named by `master`, `selfSigning` and
    /// `userSigning`, unsigned (the model reads only their public keys).
    private static func identity(of user: String, master: String, selfSigning: String, userSigning: String) -> JSONValue {
        func key(_ name: String, usage: String) -> JSONValue {
            ["user_id": .string(user), "usage": [.string(usage)], "keys": .members([ModelMember("ed25519:\(name)", .string(name))])]
        }
        return ["master_key": key(master, usage: "master"), "self_signing_key": key(selfSigning, usage: "self_signing"), "user_signing_key": key(userSigning, usage: "user_signing")]
    }
}

/// A server model with Alice and Bob in a room Alice created and Bob joined.
struct ModelWorld {
    /// The server.
    let server: MemoryHomeserver
    /// Its model.
    let model: ServerModel
    /// Alice.
    let alice: ModelClient
    /// Bob.
    let bob: ModelClient
    /// Bob's account.
    let bobAccount: ModelAccount
    /// The room ID.
    let room: String

    /// The room ID as one path segment.
    var roomPath: String {
        room.replacingOccurrences(of: "!", with: "%21").replacingOccurrences(of: ":", with: "%3A")
    }

    /// The world on a server with clock `time` whose `/sync` gives at most `timelineLimit` events of a room, set up
    /// through the routes.
    static func make(time: ManualTimeSource, timelineLimit: Int = 10) async throws -> ModelWorld {
        let server = MemoryHomeserver(time: time)
        let model = ServerModel(server: server, timelineLimit: timelineLimit)
        let alice = ModelClient(server: server, account: try model.registerUser("alice"))
        let bobAccount = try model.registerUser("bob")
        let bob = ModelClient(server: server, account: bobAccount)
        let created = await alice.call(.post, "createRoom", body: ["invite": [.string(bobAccount.userId.rawValue)]])
        let room = try #require(created.json?.field("room_id")?.textValue)
        let path = room.replacingOccurrences(of: "!", with: "%21").replacingOccurrences(of: ":", with: "%3A")
        _ = await bob.call(.post, "rooms/\(path)/join", body: [:])
        return ModelWorld(server: server, model: model, alice: alice, bob: bob, bobAccount: bobAccount, room: room)
    }
}

/// Raw client-API requests to a memory homeserver as one account, or anonymous.
struct ModelClient {
    /// The server.
    let server: MemoryHomeserver
    /// The account; anonymous when absent.
    let account: ModelAccount?

    /// `POST /register`.
    static let register = RequestPattern(.post, "/_matrix/client/v3/register")

    /// Sends `method` to `/_matrix/client/v3/<path>` and returns the status and JSON of the answer.
    func call(_ method: HTTPMethod, _ path: String, query: [String: String] = [:], body: JSONValue? = nil) async -> ModelAnswer {
        let request = ServerRequest(
            method, "/_matrix/client/v3/" + path,
            query: query.keys.sorted().map { QueryItem(name: $0, value: query[$0] ?? "") },
            body: body.map { .bytes($0.encoded()) } ?? .empty, caller: account.map { .bearer($0.accessToken) } ?? .anonymous)
        guard case .answered(let answer) = await server.exchange(request) else {
            return ModelAnswer(status: 0, json: nil)
        }
        return ModelAnswer(status: answer.status, json: try? JSONDocument.parse(answer.body).root.value())
    }

    /// The `next_batch` of an initial sync.
    func since() async throws -> String {
        try #require(await call(.get, "sync", query: ["timeout": "0"]).json?.field("next_batch")?.textValue)
    }

    /// The account's token text, which a guest upgrade carries as `guest_access_token`.
    func tokenText() -> String? {
        account?.accessToken.revealForAuthorizationHeader()
    }
}

/// A status and a JSON body.
struct ModelAnswer {
    /// The status; 0 when no answer came.
    let status: Int
    /// The body as JSON.
    let json: JSONValue?
}

extension ModelAnswer {
    /// The `/sync` answer's `next_batch`, empty when absent.
    var nextBatch: String {
        json?.field("next_batch")?.textValue ?? ""
    }

    /// The content of `user`'s member event in the invite state of `room` in a `/sync` answer.
    func inviteMemberContent(_ room: String, of user: String) -> JSONValue? {
        let events = json?.field("rooms")?.field("invite")?.field(room)?.field("invite_state")?.field("events")?.arrayElements ?? []
        return events.first { $0.field("type")?.textValue == "m.room.member" && $0.field("state_key")?.textValue == user }?.field("content")
    }

    /// The `/sync` answer's section for joined room `room`.
    func section(_ room: String) -> JSONValue? {
        json?.field("rooms")?.field("join")?.field(room)
    }

    /// A `/sync` answer's window of joined room `room` written out: the timeline's message bodies (`-` for an event
    /// without one), whether it is `limited`, and the types of its state events sorted, or `none`.
    func window(_ room: String) -> String {
        Self.describe(section(room))
    }

    /// The message bodies of a `/messages` page's `chunk` in its order (`-` for an event without one).
    var bodies: [String] {
        json?.field("chunk")?.arrayElements?.map { $0.field("content")?.field("body")?.textValue ?? "-" } ?? []
    }

    /// The receipts of joined room `room`'s `m.receipt` ephemeral events, each `<event> <type> <user>`, in order.
    func receipts(_ room: String) -> [String] {
        let events = section(room)?.field("ephemeral")?.field("events")?.arrayElements ?? []
        return events.filter { $0.field("type")?.textValue == "m.receipt" }.flatMap { event -> [String] in
            (event.field("content")?.objectMembers ?? []).flatMap { marked in
                (marked.value.objectMembers ?? []).flatMap { type in
                    (type.value.objectMembers ?? []).map { "\(marked.key.rawValue) \(type.key.rawValue) \($0.key.rawValue)" }
                }
            }
        }
    }

    /// The receipts of joined room `room`'s `m.receipt` ephemeral events, each `<event> <type> <user> <thread>` (`-` for
    /// an unthreaded one), in order.
    func threadedReceipts(_ room: String) -> [String] {
        let events = section(room)?.field("ephemeral")?.field("events")?.arrayElements ?? []
        return events.filter { $0.field("type")?.textValue == "m.receipt" }.flatMap { event -> [String] in
            (event.field("content")?.objectMembers ?? []).flatMap { marked in
                (marked.value.objectMembers ?? []).flatMap { type in
                    (type.value.objectMembers ?? []).map { user in
                        let thread = user.value.field("thread_id")?.textValue ?? "-"
                        return "\(marked.key.rawValue) \(type.key.rawValue) \(user.key.rawValue) \(thread)"
                    }
                }
            }
        }
    }

    /// A `/sync` answer's window of left room `room` written out as `window(_:)` writes a joined room's.
    func leftWindow(_ room: String) -> String {
        Self.describe(json?.field("rooms")?.field("leave")?.field(room))
    }

    /// A room section's window written out: the timeline's message bodies (`-` for an event without one), whether it is
    /// `limited`, and the types of its state events sorted, or `none`.
    private static func describe(_ section: JSONValue?) -> String {
        let bodies = section?.field("timeline")?.field("events")?.arrayElements?.map {
            $0.field("content")?.field("body")?.textValue ?? "-"
        } ?? []
        let limited = section?.field("timeline")?.field("limited") == true
        let state = section?.field("state")?.field("events")?.arrayElements?.compactMap { $0.field("type")?.textValue }.sorted() ?? []
        return "\(bodies.joined(separator: ",")); limited \(limited); state \(state.isEmpty ? "none" : state.joined(separator: ","))"
    }
}
