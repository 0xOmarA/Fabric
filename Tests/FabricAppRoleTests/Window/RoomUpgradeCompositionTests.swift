import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// Room upgrades through the production window composition (DC 9.8; `room_upgrades.md`, `room_upgrades.yaml`; the A31
/// and A32 repairs and N05): the account surface's `RoomUpgradeNavigation` follows a tombstone to its successor and a
/// create event back to its predecessor, joining through the sender's server under the name the server's versions
/// call for, with the settings' migration; Go to New Room's gate reads the successor's summary or, for a guest, its
/// guest access; and Room Settings' `RoomUpgrader` sends the plan's upgrade with the carried co-creators, or refuses it
/// before anything is queued. Weaker oracle: the homeserver's answers are scripted as a spec-following server sends
/// them (tuwunel's own successor, which lists the co-creators, needs the shared server farm).
///
/// No wait has a clock or a time limit: each waits for the window's own answer, which ends with the commit that made
/// it, or for a commit after which the store holds an intent that stays (`AppScene.committed(feed:_:)`, which fails
/// once the scene comes to rest without it).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RoomUpgradeCompositionTests {
    /// The tombstoned room, the scene's first room.
    nonisolated static let old = try! RoomId("!room0:fabric.test")
    /// The successor on another server.
    nonisolated static let successor = try! RoomId("!new:elsewhere.example")
    /// The admin who upgraded, on that server.
    nonisolated static let bob = try! UserId("@bob:elsewhere.example")
    /// The successor's join.
    nonisolated static let successorJoin = "/_matrix/client/v3/join/!new:elsewhere.example"
    /// The tombstone naming the successor, sent by Bob.
    nonisolated static let tombstone = SceneState(
        type: "m.room.tombstone", content: #"{"body":"This room has moved","replacement_room":"!new:elsewhere.example"}"#, sender: bob)

    /// One server's versions and the name the successor join's server must travel under.
    struct SuccessorCase: Sendable, CustomTestStringConvertible {
        /// The advertised versions.
        let versions: [String]
        /// The query parameter name.
        let parameter: String
        /// The case's name in the test report.
        let testDescription: String
    }

    /// v1.11 gets `server_name`, v1.12 `via`.
    nonisolated static let successorCases = [
        SuccessorCase(versions: ["v1.11"], parameter: "server_name", testDescription: "v1.11"),
        SuccessorCase(versions: ["v1.12"], parameter: "via", testDescription: "v1.12"),
    ]

    /// Go to New Room joins the successor by room ID through the tombstone sender's server, under the name the server's
    /// versions call for, and answers joined; the settings' migration, which waits for that join, then carries the old
    /// room's tag to the successor as a shared-document edit of the successor's tags; once joined, Go to New Room opens
    /// the successor and sends nothing more. The tag edit's request is never answered, so its intent stays in the store
    /// whatever the machine's speed: the wait reads a state that, once reached, holds.
    @Test(arguments: successorCases)
    func goToNewRoomJoinsThroughTheTombstoneSendersServerAndCarriesTheTags(_ routing: SuccessorCase) async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [Self.tombstone]]) { scene, account in
            scene.transport.answer(.post, Self.successorJoin, status: 200, body: #"{"room_id":"!new:elsewhere.example"}"#)
            try await scene.syncRoomAccountData(Self.old, type: "m.tag", content: #"{"tags":{"m.favourite":{"order":0.5}}}"#, in: account.key)
            try await scene.recordFacts(versions: routing.versions, of: account.key)
        }
        await open.waitUntilOwned()
        let upgrades = open.session.surface.upgrades
        let successorTags = LaneKey.sharedDocument(.roomTags(Self.successor)).encoded
        let readers = open.session.surface.readers

        // Act
        let first = await upgrades.goToSuccessor(from: Self.old, access: .member, mayJoin: true)
        let edits = await open.scene.committed(feed: open.session.surface.feed) { () async -> [String]? in
            let lanes = try? await readers.read { snapshot throws(StoreFailure) in try snapshot.query(IntentLanesOfKind.byKind, "sync.sharedDocumentEdit") }.value
            return lanes?.contains(successorTags) == true ? lanes : nil
        }
        let second = await upgrades.goToSuccessor(from: Self.old, access: .member, mayJoin: true)
        let joins = open.scene.transport.requests(.post, Self.successorJoin)
        await open.close()

        // Assert
        #expect(first == .joined(.successor(Self.successor)))
        #expect(edits == [successorTags])
        #expect(second == .open(.successor(Self.successor)))
        #expect(joins.map { JoinRoutingCompositionTests.items($0) } == [[ServerItem(name: routing.parameter, value: "elsewhere.example")]])
    }

    /// Join Earlier Room joins the predecessor the create event names through the create sender's server and lands at
    /// its live end, the store holding none of the old room's state.
    @Test func goToEarlierRoomJoinsThroughTheCreateSendersServer() async throws {
        // Arrange
        let create = SceneState(type: "m.room.create", content: #"{"room_version":"11","predecessor":{"room_id":"!old:elsewhere.example"}}"#, sender: Self.bob)
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [create]]) { scene, account in
            scene.transport.answer(.post, "/_matrix/client/v3/join/!old:elsewhere.example", status: 200, body: #"{"room_id":"!old:elsewhere.example"}"#)
            try await scene.recordFacts(versions: ["v1.12"], of: account.key)
        }
        await open.waitUntilOwned()

        // Act
        let outcome = await open.session.surface.upgrades.goToPredecessor(from: Self.old, access: .member, mayJoin: true)
        let joins = open.scene.transport.requests(.post, "/_matrix/client/v3/join/!old:elsewhere.example")
        await open.close()

        // Assert
        #expect(outcome == .joined(.predecessor(try RoomId("!old:elsewhere.example"), at: .liveEnd)))
        #expect(joins.map { JoinRoutingCompositionTests.items($0) } == [[ServerItem(name: "via", value: "elsewhere.example")]])
    }

    /// From the successor, the old room the user is still joined to opens at its tombstone with no request, though the
    /// room list hides it behind its joined successor.
    @Test func predecessorLinkOpensJoinedOldRoomEvenWhenHiddenFromTheList() async throws {
        // Arrange
        let moved = SceneState(type: "m.room.tombstone", content: #"{"body":"moved","replacement_room":"!room1:fabric.test"}"#)
        let create = SceneState(type: "m.room.create", content: #"{"room_version":"11","predecessor":{"room_id":"!room0:fabric.test"}}"#)
        let open = try await OpenWindow.launch(rooms: 2, state: [0: [moved], 1: [create]])
        await open.waitUntilOwned()

        // Act
        let outcome = await open.session.surface.upgrades.goToPredecessor(from: try RoomId("!room1:fabric.test"), access: .member, mayJoin: false)
        let joins = open.scene.transport.paths(.post, prefix: "/_matrix/client/v3/join/")
        let listed = try await RoomListPages(reader: RepositoryReader(readers: open.session.surface.readers, area: .roomList, migrations: .empty))
            .firstPage(limit: try PageLimit(500)).value.items.map(\.room)
        await open.close()

        // Assert
        #expect(outcome == .open(.predecessor(Self.old, at: .tombstone(try EventId("$room0-state0")))))
        #expect(joins.isEmpty)
        #expect(listed == [try RoomId("!room1:fabric.test")])
    }

    /// One answer of the successor's summary and the offer it gives.
    struct GateCase: Sendable, CustomTestStringConvertible {
        /// The summary's `join_rule`.
        let rule: String
        /// Its `room_version`.
        let version: String
        /// The offer.
        let offer: SuccessorOffer
        /// The case's name in the test report.
        let testDescription: String
    }

    /// A public successor offers the join, an invite-only one the caption, and one whose version the user's server does
    /// not offer the caption naming the server.
    nonisolated static let gateCases: [GateCase] = [
        GateCase(rule: "public", version: "11", offer: .join(successorLink), testDescription: "public"),
        GateCase(rule: "invite", version: "11", offer: .caption(.needsInvitation), testDescription: "invite"),
        GateCase(rule: "public", version: "99", offer: .caption(.versionUnsupported(try! ServerName("fabric.test"))), testDescription: "version not offered"),
    ]

    /// The link the store holds to the successor.
    nonisolated static let successorLink = SuccessorLink(
        room: successor, tombstoneSender: bob, body: "This room has moved", tombstone: try! EventId("$room0-state0"), membership: .unknown(.notYetLoaded))

    /// Go to New Room's gate reads a full account's successor summary through the tombstone sender's server and runs the
    /// join conditions on it.
    @Test(arguments: gateCases)
    func goToNewRoomGateReadsTheSuccessorSummary(_ gate: GateCase) async throws {
        // Arrange
        let summary =
            #"{"room_id":"!new:elsewhere.example","num_joined_members":3,"world_readable":false,"guest_can_join":false,"join_rule":"\#(gate.rule)","room_version":"\#(gate.version)"}"#
        let capabilities = #"{"capabilities":{"m.room_versions":{"default":"11","available":{"10":"stable","11":"stable","12":"stable"}}}}"#
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [Self.tombstone]]) { scene, account in
            scene.transport.answer(.get, "/_matrix/client/v1/room_summary/!new:elsewhere.example", status: 200, body: summary)
            try await scene.recordFacts(versions: ["v1.15"], capabilities: capabilities, of: account.key)
        }
        await open.waitUntilOwned()

        // Act
        let offer = await open.session.surface.upgrades.offer(for: Self.old, access: .member)
        let reads = open.scene.transport.requests(.get, "/_matrix/client/v1/room_summary/!new:elsewhere.example")
        let joins = open.scene.transport.paths(.post, prefix: "/_matrix/client/v3/join/")
        await open.close()

        // Assert
        #expect(offer == gate.offer)
        #expect(reads.map { $0.query("via") } == ["elsewhere.example"])
        #expect(joins.isEmpty)
    }

    /// A guest's gate reads the successor's `m.room.guest_access` by a state read, never its summary: a value other than
    /// `can_join` gives the guest caption.
    @Test func guestGateReadsTheSuccessorsGuestAccess() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, access: .guest, state: [0: [Self.tombstone]]) { scene, account in
            scene.transport.answer(
                .get, pathPrefix: "/_matrix/client/v3/rooms/!new:elsewhere.example/state/m.room.guest_access", status: 200, body: #"{"guest_access":"forbidden"}"#)
            try await scene.recordFacts(versions: ["v1.15"], of: account.key)
        }
        await open.waitUntilOwned()

        // Act
        let offer = await open.session.surface.upgrades.offer(for: Self.old, access: .guest)
        let summaries = open.scene.transport.paths(.get, prefix: "/_matrix/client/v1/room_summary/")
        await open.close()

        // Assert
        #expect(offer == .caption(.guestsNotAllowed))
        #expect(summaries.isEmpty)
    }

    /// Room Settings' upgrade of a version 12 room through the window's backend sends the plan's target with the room's
    /// other creators as `additional_creators`, and answers with the replacement the server named.
    @Test func upgradeFromRoomSettingsBackendKeepsCoCreators() async throws {
        // Arrange
        let create = SceneState(type: "m.room.create", content: #"{"room_version":"12","additional_creators":["@me:fabric.test","@carol:fabric.test"]}"#)
        let capabilities = #"{"capabilities":{"m.room_versions":{"default":"12","available":{"12":"stable","13":"unstable"}}}}"#
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [create]]) { scene, account in
            Self.answerUpgrade(on: scene.transport)
            try await scene.recordFacts(versions: ["v1.16"], capabilities: capabilities, of: account.key)
        }
        await open.waitUntilOwned()
        let upgrader = open.session.surface.admin.upgrader
        guard case .plan(let plan) = await upgrader.plan(of: Self.old) else {
            Issue.record("no plan")
            await open.close()
            return
        }

        // Act
        let outcome = await upgrader.upgrade(plan, to: .version(RoomVersion(try RoomVersionId("13"))), creators: .carried)
        let bodies = open.scene.transport.requests(.post, "/_matrix/client/v3/rooms/!room0:fabric.test/upgrade").map(\.json)
        await open.close()

        // Assert
        #expect(outcome == .upgraded(try RoomId("!next:fabric.test")))
        #expect(bodies == [["new_version": "13", "additional_creators": ["@alice:fabric.test", "@carol:fabric.test"]]])
    }

    /// An upgrade of a version 11 room by an admin, with no creators to carry, sends only `new_version`, the server's
    /// default, with no `additional_creators` key.
    @Test func upgradeWithoutCreatorsOmitsTheKey() async throws {
        // Arrange
        let capabilities = #"{"capabilities":{"m.room_versions":{"default":"12","available":{"11":"stable","12":"stable"}}}}"#
        let admin = SceneState(type: "m.room.power_levels", content: #"{"users":{"@alice:fabric.test":100,"@me:fabric.test":100}}"#)
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [admin]]) { scene, account in
            Self.answerUpgrade(on: scene.transport)
            try await scene.recordFacts(versions: ["v1.16"], capabilities: capabilities, of: account.key)
        }
        await open.waitUntilOwned()
        let upgrader = open.session.surface.admin.upgrader
        guard case .plan(let plan) = await upgrader.plan(of: Self.old) else {
            Issue.record("no plan")
            await open.close()
            return
        }

        // Act
        let outcome = await upgrader.upgrade(plan, to: .serverDefault, creators: .carried)
        let bodies = open.scene.transport.requests(.post, "/_matrix/client/v3/rooms/!room0:fabric.test/upgrade").map(\.json)
        await open.close()

        // Assert
        #expect(outcome == .upgraded(try RoomId("!next:fabric.test")))
        #expect(bodies == [["new_version": "12"]])
    }

    /// Scripts the server of an upgrade of the scene's first room: the read-back of its tombstone finds none (`404
    /// M_NOT_FOUND`, `RoomAdminRequests.readBack` reads it before sending a request whose outcome must be verifiable) and
    /// the upgrade answers `!next:fabric.test`.
    static func answerUpgrade(on transport: CountingTransport) {
        transport.answer(
            .get, pathPrefix: "/_matrix/client/v3/rooms/!room0:fabric.test/state/m.room.tombstone", status: 404,
            body: #"{"errcode":"M_NOT_FOUND","error":"Event not found."}"#)
        transport.answer(.post, "/_matrix/client/v3/rooms/!room0:fabric.test/upgrade", status: 200, body: #"{"replacement_room":"!next:fabric.test"}"#)
    }

    /// An upgrade to a version the server does not list is refused by the plan: no intent is queued and nothing is sent.
    @Test func upgradeToAnUnlistedVersionIsRefusedBeforeQueueing() async throws {
        // Arrange
        let capabilities = #"{"capabilities":{"m.room_versions":{"default":"11","available":{"10":"stable","11":"stable"}}}}"#
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.recordFacts(versions: ["v1.16"], capabilities: capabilities, of: account.key)
        }
        await open.waitUntilOwned()
        let upgrader = open.session.surface.admin.upgrader
        guard case .plan(let plan) = await upgrader.plan(of: Self.old) else {
            Issue.record("no plan")
            await open.close()
            return
        }

        // Act
        let outcome = await upgrader.upgrade(plan, to: .version(.known(.v12)), creators: .carried)
        let kinds = try await open.scene.intentKinds(of: open.account.key)
        let sent = open.scene.transport.paths(.post, prefix: "/_matrix/client/v3/rooms/!room0:fabric.test/upgrade")
        await open.close()

        // Assert
        #expect(outcome == .refused(.versionNotOffered(.known(.v12))))
        #expect(!kinds.contains("sync.roomAdmin"))
        #expect(sent.isEmpty)
    }
}

/// The stored lanes of the intents of one kind, in creation order.
enum IntentLanesOfKind: StoreQuery {
    /// By kind.
    case byKind

    /// The kind.
    typealias Bindings = String
    /// The lane's stored text.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT lane FROM intent WHERE kind = ? AND lane IS NOT NULL ORDER BY created_commit" }
    /// `work`.
    var module: SchemaModuleID { SchemaModuleID("work") }
}
