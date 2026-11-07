import FabricAPI
import FabricCore
import FabricJSON
import FabricTestServer
import FabricTestTime
import Foundation
import Testing

/// `ServerModel`'s typing, redaction, tag, knock and upgrade routes: the mechanics a single request to tuwunel cannot
/// show (FakeServerModelInteropTests checks each rule against tuwunel): typing that expires on the server clock and
/// answers a parked `/sync`, what each room version's redaction algorithm keeps and where a redaction shows, a space's
/// children moved by an upgrade, `knock_restricted` by room version, and tags reaching another device.
struct ServerModelRoomActionTests {
    /// Alice types with a timeout of 60 s, which the server clamps to 45 s: after 45 s of the server clock Bob still
    /// sees her typing, and once the clock passes the deadline his next `/sync` shows nobody typing.
    @Test func typingExpiresOnceTheServerClockPassesItsClampedDeadline() async throws {
        // Arrange
        let time = ManualTimeSource()
        let world = try await ModelWorld.make(time: time)
        let since = try await world.bob.since()
        let alice = try #require(world.alice.account).userId.rawValue
        _ = await world.alice.call(.put, "rooms/\(world.roomPath)/typing/\(ServerModelForkTests.segment(alice))", body: ["typing": true, "timeout": 60000])

        // Act
        await time.advance(by: .seconds(45))
        let atDeadline = await world.bob.call(.get, "sync", query: ["since": since, "timeout": "0"])
        await time.advance(by: .milliseconds(1))
        let past = await world.bob.call(.get, "sync", query: ["since": atDeadline.nextBatch, "timeout": "0"])

        // Assert
        #expect(atDeadline.typing(world.room) == [alice])
        #expect(past.typing(world.room) == [])
    }

    /// Bob's long poll is parked; Alice starting to type answers it at once with the room's `m.typing`, from the typing
    /// route.
    @Test func typingAnswersTheParkedSyncOfARoomMate() async throws {
        // Arrange
        let time = ManualTimeSource()
        let world = try await ModelWorld.make(time: time)
        let since = try await world.bob.since()
        let alice = try #require(world.alice.account).userId.rawValue
        let poll = time.activity.root("bob") { await world.bob.call(.get, "sync", query: ["since": since, "timeout": "30000"]) }
        _ = await world.server.awaitRequest(.sync, count: 2)
        await time.settle()

        // Act
        _ = await world.alice.call(.put, "rooms/\(world.roomPath)/typing/\(ServerModelForkTests.segment(alice))", body: ["typing": true, "timeout": 30000])
        let disposition = world.server.exchanges(matching: .sync).last?.disposition
        world.server.shutDown()
        let answer = await poll.value

        // Assert
        #expect(disposition == .answered(status: 200, by: .route("model.rooms")))
        #expect(answer.typing(world.room) == [alice])
    }

    /// Alice redacts the power levels of a version 10 room and of a version 11 room: the version 11 algorithm keeps
    /// `invite`, the version 10 one does not; both keep the other listed keys and drop the rest.
    @Test func redactingPowerLevelsKeepsWhatTheRoomVersionKeeps() async throws {
        // Arrange
        let world = try await ModelWorld.make(time: ManualTimeSource())
        var kept: [String: String] = [:]

        // Act
        for version in ["10", "11"] {
            let created = await world.alice.call(.post, "createRoom", body: ["room_version": .string(version)])
            let room = ServerModelForkTests.segment(created.json?.field("room_id")?.textValue ?? "")
            let levels = await world.alice.call(.get, "rooms/\(room)/state/m.room.power_levels/", query: ["format": "event"])
            let event = ServerModelForkTests.segment(levels.json?.field("event_id")?.textValue ?? "")
            _ = await world.alice.call(.put, "rooms/\(room)/redact/\(event)/r\(version)", body: [:])
            let after = await world.alice.call(.get, "rooms/\(room)/state/m.room.power_levels/")
            kept[version] = (after.json?.objectMembers ?? []).map(\.key.rawValue).sorted().joined(separator: ",")
        }

        // Assert
        #expect(kept["10"] == "ban,events,events_default,kick,redact,state_default,users,users_default")
        #expect(kept["11"] == "ban,events,events_default,invite,kick,redact,state_default,users,users_default")
    }

    /// Alice redacts her topic and Bob his message: the topic state reads `{}`, and Bob's initial `/sync` and a
    /// `/messages` page give his message with empty content and an `unsigned` holding the redaction in
    /// `redacted_because` and nothing else, so no `transaction_id` for Bob's own device any more.
    @Test func aRedactedEventIsRedactedInStateSyncAndHistory() async throws {
        // Arrange
        let world = try await ModelWorld.make(time: ManualTimeSource())
        let topic = await world.alice.call(.put, "rooms/\(world.roomPath)/state/m.room.topic/", body: ["topic": "secret"])
        let message = await world.bob.call(.put, "rooms/\(world.roomPath)/send/m.room.message/m1", body: ["body": "oops"])
        let messageId = message.json?.field("event_id")?.textValue ?? ""

        // Act
        _ = await world.alice.call(
            .put, "rooms/\(world.roomPath)/redact/\(ServerModelForkTests.segment(topic.json?.field("event_id")?.textValue ?? ""))/t1", body: [:])
        let redaction = await world.bob.call(.put, "rooms/\(world.roomPath)/redact/\(ServerModelForkTests.segment(messageId))/t2", body: ["reason": "typo"])
        let state = await world.bob.call(.get, "rooms/\(world.roomPath)/state/m.room.topic/")
        let initial = await world.bob.call(.get, "sync", query: ["timeout": "0"])
        let page = await world.bob.call(.get, "rooms/\(world.roomPath)/messages", query: ["dir": "b", "limit": "5"])
        let inSync = initial.section(world.room)?.field("timeline")?.field("events")?.arrayElements?.first { $0.field("event_id")?.textValue == messageId }
        let inPage = page.json?.field("chunk")?.arrayElements?.first { $0.field("event_id")?.textValue == messageId }

        // Assert
        #expect(state.json == [:])
        #expect(inSync?.field("content") == [:])
        #expect(inSync?.field("unsigned")?.field("redacted_because")?.field("event_id") == redaction.json?.field("event_id"))
        #expect(inSync?.field("unsigned")?.objectMembers?.map(\.key.rawValue) == ["redacted_because"])
        #expect(inPage?.field("content") == [:])
        #expect(inPage?.field("unsigned")?.objectMembers?.map(\.key.rawValue) == ["redacted_because"])
        #expect(inPage?.field("unsigned")?.field("redacted_because")?.field("content")?.field("reason") == "typo")
    }

    /// Alice upgrades a space with a child: the successor holds the child with `via` set to her server, and its create
    /// event keeps the space type.
    @Test func upgradingASpaceMovesItsChildrenWithTheUpgradersServerAsVia() async throws {
        // Arrange
        let world = try await ModelWorld.make(time: ManualTimeSource())
        let space = await world.alice.call(.post, "createRoom", body: ["creation_content": ["type": "m.space"]])
        let spacePath = ServerModelForkTests.segment(space.json?.field("room_id")?.textValue ?? "")
        _ = await world.alice.call(.put, "rooms/\(spacePath)/state/m.space.child/\(world.roomPath)", body: ["via": ["elsewhere.org"]])

        // Act
        let upgraded = await world.alice.call(.post, "rooms/\(spacePath)/upgrade", body: ["new_version": "12"])
        let successor = ServerModelForkTests.segment(upgraded.json?.field("replacement_room")?.textValue ?? "")
        let child = await world.alice.call(.get, "rooms/\(successor)/state/m.space.child/\(world.roomPath)")
        let create = await world.alice.call(.get, "rooms/\(successor)/state/m.room.create/")

        // Assert
        #expect(upgraded.status == 200)
        #expect(child.json == ["via": ["example.org"]])
        #expect(create.json?.field("type") == "m.space")
    }

    /// A `knock_restricted` join rule takes Carol's knock in a version 10 room and refuses it in a version 9 room.
    @Test func knockRestrictedTakesKnocksFromVersionTen() async throws {
        // Arrange
        let world = try await ModelWorld.make(time: ManualTimeSource())
        let carol = ModelClient(server: world.server, account: try world.model.registerUser("carol"))
        let rule: JSONValue = [["type": "m.room.join_rules", "content": ["join_rule": "knock_restricted", "allow": []]]]
        var outcomes: [String: Int] = [:]

        // Act
        for version in ["9", "10"] {
            let created = await world.alice.call(.post, "createRoom", body: ["room_version": .string(version), "initial_state": rule])
            let room = ServerModelForkTests.segment(created.json?.field("room_id")?.textValue ?? "")
            outcomes[version] = await carol.call(.post, "knock/\(room)", body: [:]).status
        }

        // Assert
        #expect(outcomes == ["9": 403, "10": 200])
    }

    /// Bob tags the room on one device: his other device's parked long poll is answered with the room's `m.tag`.
    @Test func aTagAnswersTheParkedSyncOfTheUsersOtherDevice() async throws {
        // Arrange
        let time = ManualTimeSource()
        let world = try await ModelWorld.make(time: time)
        let other = ModelClient(server: world.server, account: try world.model.addDevice(for: world.bobAccount))
        let since = try await other.since()
        let half = JSONValue.number(try JSONNumber("0.5"))
        let poll = time.activity.root("other") { await other.call(.get, "sync", query: ["since": since, "timeout": "30000"]) }
        _ = await world.server.awaitRequest(.sync, count: 2)
        await time.settle()

        // Act
        let tagged = await world.bob.call(
            .put, "user/\(ServerModelForkTests.segment(world.bobAccount.userId.rawValue))/rooms/\(world.roomPath)/tags/m.favourite", body: ["order": half])
        world.server.shutDown()
        let answer = await poll.value

        // Assert
        #expect(tagged.status == 200)
        let accountData = answer.section(world.room)?.field("account_data")?.field("events")?.arrayElements ?? []
        #expect(accountData.map { $0.field("type") } == ["m.tag"])
        #expect(accountData.first?.field("content") == ["tags": ["m.favourite": ["order": half]]])
    }
}
