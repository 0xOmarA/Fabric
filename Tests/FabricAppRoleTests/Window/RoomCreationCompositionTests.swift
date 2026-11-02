import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Observation
import Testing

/// New Room through the production composition (W12.1, W12.2; R023, R052, R058, R060, owner decisions 3 and 15): the
/// window's creator records the `createRoom` request it built for the server's room versions, refuses before queueing
/// what the server or the space does not allow, and hands a room created in a space to its creation intent, which lists
/// it in the space once it exists; the New Room form offers what the stored server facts allow.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RoomCreationCompositionTests {
    /// A space in which the account is an admin.
    static let team = try! RoomId("!team:fabric.test")
    /// A space in which the account is an ordinary member.
    static let club = try! RoomId("!club:fabric.test")
    /// Power levels in which the account is an admin.
    static let ownPower = SceneState(type: "m.room.power_levels", content: #"{"users":{"@alice:fabric.test":100,"@me:fabric.test":100}}"#)
    /// Power levels in which only Alice is an admin, so the account is below the default state level of 50.
    static let alicePower = SceneState(type: "m.room.power_levels", content: #"{"users":{"@alice:fabric.test":100}}"#)
    /// A server whose default version 6 has no `restricted` rule and whose newest stable version is 12.
    static let modern = #"{"capabilities":{"m.room_versions":{"default":"6","available":{"6":"stable","9":"stable","12":"stable","13":"unstable"}}}}"#
    /// A server that creates rooms in version 6 only.
    static let old = #"{"capabilities":{"m.room_versions":{"default":"6","available":{"6":"stable"}}}}"#

    /// Launches over one room, the spaces `team` (the account an admin) and `club` (an ordinary member), with the server
    /// facts' capabilities `capabilities`. The scene's wire answers no `createRoom`, so a queued creation stays queued.
    static func launch(capabilities: String) async throws -> OpenWindow {
        try await OpenWindow.launch(rooms: 1) { scene, account in
            let room = try RoomId("!room0:fabric.test")
            try await scene.join(
                [
                    SceneRoom(room: Self.team, name: "Team", children: [room], state: [Self.ownPower]),
                    SceneRoom(room: Self.club, name: "Club", children: [room], state: [Self.alicePower]),
                ], in: account.key)
            try await scene.recordFacts(versions: ["v1.12"], capabilities: capabilities, of: account.key)
        }
    }

    /// Submits `spec` through the window's creator and returns as soon as the creator answers (a refusal before
    /// queueing) or a new creation intent is in the store (the creation was queued; the creator would wait for a server
    /// the scene does not have, so it is cancelled). Both are read from events, never from a clock: the creator's answer,
    /// and every commit the window's feed carries, subscribed to before the submission.
    static func submit(_ spec: CreateRoomSpec, through open: OpenWindow) async throws -> CreatorAnswer {
        let creator = open.session.surface.forms.creator
        let subscription = open.session.surface.feed.subscribeToEveryCommit()
        let before = try await open.scene.intentKinds(of: open.account.key).filter { $0 == CreateRoomKind.id.rawValue }.count
        let (answers, continuation) = AsyncStream<CreatorAnswer>.makeStream()
        let creating = Task {
            _ = continuation.yield(.answered(await creator.create(spec)))
        }
        let watching = Task {
            var wakeups = subscription.wakeups.makeAsyncIterator()
            while await wakeups.next() != nil {
                _ = subscription.drain()
                let kinds = (try? await open.scene.intentKinds(of: open.account.key)) ?? []
                if kinds.filter({ $0 == CreateRoomKind.id.rawValue }).count > before {
                    _ = continuation.yield(.queued)
                    return
                }
            }
        }
        var iterator = answers.makeAsyncIterator()
        let answer = await iterator.next()
        creating.cancel()
        watching.cancel()
        await creating.value
        await watching.value
        continuation.finish()
        return answer ?? .answered(.failed(.connection(.cancelled)))
    }

    /// A private encrypted room and a public space submitted through the window's creator record the request of their
    /// kind: visibility and preset, the address, the space type and `events_default` 100 only for the space, the
    /// encryption state only for the encrypted room, and no room version for rooms the server's default can hold.
    @Test func newRoomFormSendsTheRequestPerKind() async throws {
        // Arrange
        let open = try await Self.launch(capabilities: Self.modern)
        let room = CreateRoomSpec(name: "Plans", topic: "Weekly", visibility: .privateRoom, encrypted: true, addressLocalPart: nil, invitees: [], isSpace: false)
        let space = CreateRoomSpec(name: "Guild", topic: nil, visibility: .publicRoom, encrypted: false, addressLocalPart: "guild", invitees: [], isSpace: true)

        // Act
        let answers = [try await Self.submit(room, through: open), try await Self.submit(space, through: open)]
        guard answers == [.queued, .queued] else {
            Issue.record("the creations were answered \(answers)")
            await open.close()
            return
        }
        let requests = try await open.payloads(of: CreateRoomKind.self, count: 2).map(\.request)
        await open.close()

        // Assert
        #expect(requests.map(\.visibility) == [.private, .public])
        #expect(requests.map(\.preset) == [.privateChat, .publicChat])
        #expect(requests.map(\.roomAliasName) == [nil, "guild"])
        #expect(requests.map(\.topic) == ["Weekly", nil])
        #expect(requests.map { $0.creationContent?["type"] } == [nil, "m.space"])
        #expect(requests.map { $0.initialState?.map(\.type) } == [["m.room.encryption"], []])
        #expect(requests.map(\.powerLevelContentOverride) == [nil, ["events_default": 100]])
        #expect(requests.map(\.roomVersion) == [nil, nil])
    }

    /// A room for the members of a space, created inside it, is recorded in the newest stable version the server lists
    /// with `restricted` (its default has none), with the `restricted` rule naming the space and the canonical parent in
    /// its initial state, and its creation names the space as its purpose, so the creation intent itself lists the room
    /// in the space once it exists (CR-W12-98), with no further step of the form.
    @Test func createRoomRestrictedToASpaceWritesTheAllowRuleAndHandsItsPlaceToTheCreation() async throws {
        // Arrange
        let open = try await Self.launch(capabilities: Self.modern)
        let spec = CreateRoomSpec(
            name: "Plans", topic: nil, visibility: .privateRoom, encrypted: false, addressLocalPart: nil, invitees: [], isSpace: false,
            joining: .spaceMembers(Self.team), place: .inSpace(Self.team))

        // Act
        let answer = try await Self.submit(spec, through: open)
        guard answer == .queued else {
            Issue.record("the creation was answered \(answer)")
            await open.close()
            return
        }
        let payloads = try await open.payloads(of: CreateRoomKind.self, count: 1)
        await open.close()

        // Assert
        #expect(payloads.map(\.purpose) == [.roomInSpace(Self.team)])
        #expect(payloads.map(\.request.roomVersion) == ["12"])
        #expect(payloads.map { $0.request.initialState?.map(\.type) } == [["m.room.join_rules", "m.space.parent"]])
        #expect(
            payloads.map { $0.request.initialState?.map(\.content) }
                == [
                    [
                        ["join_rule": "restricted", "allow": [["type": "m.room_membership", "room_id": "!team:fabric.test"]]],
                        ["via": ["fabric.test"], "canonical": true],
                    ]
                ])
    }

    /// What the server or the space does not allow is refused before anything is queued: a space-members room on a
    /// server with no version that has `restricted`, a room in a space where the account may not add rooms, and a topic
    /// over the limit handed to the backend directly.
    @Test func creationTheServerOrTheSpaceDoesNotAllowIsRefusedBeforeQueueing() async throws {
        // Arrange
        let open = try await Self.launch(capabilities: Self.old)
        let spec = { (joining: CreationJoining, place: CreationPlace, topic: String?) in
            CreateRoomSpec(
                name: "Plans", topic: topic, visibility: .privateRoom, encrypted: false, addressLocalPart: nil, invitees: [], isSpace: false,
                joining: joining, place: place)
        }
        let long = String(repeating: "t", count: RoomTopicLimit.maximum + 1)

        // Act
        let restricted = try await Self.submit(spec(.spaceMembers(Self.team), .standalone, nil), through: open)
        let club = try await Self.submit(spec(.byVisibility, .inSpace(Self.club), nil), through: open)
        let topic = try await Self.submit(spec(.byVisibility, .standalone, long), through: open)
        let kinds = try await open.scene.intentKinds(of: open.account.key)
        await open.close()

        // Assert
        #expect(restricted == .answered(.refused(.versionNotOffered)))
        guard case .answered(.refused(.placement(.belowChildLevel(.belowLevel(let required))))) = club else {
            Issue.record("the room in the club was \(club)")
            return
        }
        #expect(required.level == 50)
        #expect(topic == .answered(.refused(.topicTooLong(maximum: 1_000))))
        #expect(!kinds.contains(CreateRoomKind.id.rawValue))
    }

    /// File › New Room builds its form with the offer the stored server facts allow: a server listing version 12 as
    /// stable (its default 6 has neither feature) offers co-creators and a space-members rule.
    @Test func newRoomFormOffersWhatTheStoredRoomVersionsAllow() async throws {
        // Arrange
        let open = try await Self.launch(capabilities: Self.modern)

        // Act
        open.window.perform(.newRoom)
        let form = open.window.form?.kind
        let offer = open.session.creationOffer
        await open.close()

        // Assert
        guard case .createRoom(let model) = form else {
            Issue.record("New Room did not show its form")
            return
        }
        #expect(offer == RoomCreationOffer(spaceMembers: .offered, coCreators: .offered))
        #expect(model.offer == offer)
    }

    /// Server facts the owning runtime records while the window is open move the session's offer with them: a server
    /// that creates rooms in version 6 only starts listing version 12, so the session and the next File › New Room
    /// form offer co-creators and a space-members rule without the window being opened again. The wait is woken by the
    /// session's capabilities, which the same read of the stored facts updates just before the offer.
    @Test func creationOfferFollowsServerFactsRecordedWhileTheWindowIsOpen() async throws {
        // Arrange
        let open = try await Self.launch(capabilities: Self.old)
        await open.waitUntilOwned()
        let owner = try #require(await open.composition.process?.runtime.coordinator.runtime(of: open.account.key))
        let newer = try Self.facts(versions: ["v1.12", "v1.13"], capabilities: Self.modern)
        let before = open.session.creationOffer

        // Act
        let changes = Self.changes(of: open.session.capabilities)
        _ = try await owner.writer.write(.commandImport(TraceID.random()), context: AppScene.context) { txn throws(StoreFailure) in
            try ServerFactsRecord.record(newer, in: &txn)
        }
        await Self.until(changes, of: open.session.capabilities) { $0.versions == newer.versions }
        let after = open.session.creationOffer
        open.window.perform(.newRoom)
        let form = open.window.form?.kind
        await open.close()

        // Assert
        #expect(before == .plainRoomsOnly)
        #expect(after == RoomCreationOffer(spaceMembers: .offered, coCreators: .offered))
        guard case .createRoom(let model) = form else {
            Issue.record("New Room did not show its form")
            return
        }
        #expect(model.offer == after)
    }

    /// Server facts whose server advertises `versions` and answered `/capabilities` with the JSON text `capabilities`.
    static func facts(versions: [String], capabilities: String) throws -> ServerFacts {
        ServerFacts(
            versions: .known(SupportedVersions(versions: versions)),
            capabilities: .known(try ServerCapabilities(json: try JSONDocument.parse(Array(capabilities.utf8)).root)),
            mediaConfig: .unknown(.notYetLoaded), authMetadata: .unknown(.notYetLoaded), refreshedAt: try CommitSeq(2))
    }

    /// A stream that yields each time `capabilities` change, observed from the moment of the call, so a change made right
    /// after it is never missed.
    static func changes(of capabilities: LiveCapabilities) -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        observe(capabilities, into: continuation)
        return stream
    }

    /// Yields to `continuation` at the next change of `capabilities` and observes them again.
    static func observe(_ capabilities: LiveCapabilities, into continuation: AsyncStream<Void>.Continuation) {
        withObservationTracking {
            _ = capabilities.current
        } onChange: {
            Task { @MainActor in
                _ = continuation.yield()
                observe(capabilities, into: continuation)
            }
        }
    }

    /// Returns once `capabilities` satisfy `done`, woken only by `changes`; the session updates its creation offer in
    /// the same main-actor turn as its capabilities, so the offer is current when this returns.
    static func until(_ changes: AsyncStream<Void>, of capabilities: LiveCapabilities, _ done: (AccountCapabilities) -> Bool) async {
        var wakeups = changes.makeAsyncIterator()
        while !done(capabilities.current) {
            guard await wakeups.next() != nil else {
                return
            }
        }
    }
}

/// How one submission through the window's creator went, without a server to answer it.
enum CreatorAnswer: Equatable, Sendable {
    /// The creator answered at once: a refusal before anything was queued.
    case answered(RoomCreationOutcome)
    /// The creation was queued: its intent is in the store.
    case queued
}
