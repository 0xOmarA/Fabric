import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Observation
import Testing

/// Pinned events and active server notices as the production window composes them (DC 9.9, 9.11, 13.3; DESIGN 3.8.5,
/// 3.13; `m.room.pinned_events.yaml`, `server_notices.md`): the shown account's `AccountPins` records Pin and Unpin as
/// shared-document edits the owner sends as the spec's state `PUT`, refuses an edit the room's power levels forbid,
/// and fetches unknown pins through the lease's event loader; the session's `AccountServerNotices` follows what `/sync`
/// brings. Weaker oracle: the homeserver's answers are scripted as a spec-following server sends them.
///
/// No wait has a clock or a time limit: a test waits for the account's ownership, for the write on the wire
/// (`firstWrite(under:)`), for commits (`CommitWait`) or for the notices' own observation callbacks.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct PinsCompositionTests {
    /// The room.
    static let room = try! RoomId("!room0:fabric.test")
    /// The path of the room's pinned list.
    static let pinsPath = "/_matrix/client/v3/rooms/!room0:fabric.test/state/m.room.pinned_events/"

    /// The room's state pins `$a` and an event the store lacks, and the account's power reaches the state default;
    /// pinning `$b` sends one `PUT` of the list the server holds with `$b` appended, keeping the unknown entry.
    @Test func pinningThroughTheWindowAppendsAndKeepsUnknownEntries() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [Self.moderator, Self.pins(#"["$a:fabric.test","$unknown"]"#)]]) { scene, account in
            try await scene.sync(
                [SceneMessage.text("$a:fabric.test", in: Self.room, body: "a", at: 1_700_000_100_000), SceneMessage.text("$b:fabric.test", in: Self.room, body: "b", at: 1_700_000_200_000)],
                in: account.key)
            Self.script(scene.transport, before: #"["$a:fabric.test","$unknown"]"#, after: #"["$a:fabric.test","$unknown","$b:fabric.test"]"#)
        }
        await open.waitUntilOwned()

        // Act
        let event = try EventId("$b:fabric.test")
        let pins = open.session.surface.pins
        let outcome = await open.scene.settled { await pins.pin(event, in: Self.room) }
        let write = outcome == .recorded ? await open.scene.transport.firstWrite(under: Self.pinsPath) : nil
        await open.close()

        // Assert
        #expect(outcome == .recorded)
        #expect(write?.method == .put)
        #expect(write?.path == Self.pinsPath)
        #expect(try Self.pinned(in: write) == ["$a:fabric.test", "$unknown", "$b:fabric.test"])
    }

    /// Unpinning removes every copy of the event from the list the server holds, in one `PUT`.
    @Test func unpinningRemovesEveryCopy() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [Self.moderator, Self.pins(#"["$a:fabric.test","$b:fabric.test","$a:fabric.test"]"#)]]) {
            scene, account in
            try await scene.sync([SceneMessage.text("$a:fabric.test", in: Self.room, body: "a", at: 1_700_000_100_000)], in: account.key)
            Self.script(scene.transport, before: #"["$a:fabric.test","$b:fabric.test","$a:fabric.test"]"#, after: #"["$b:fabric.test"]"#)
        }
        await open.waitUntilOwned()

        // Act
        let event = try EventId("$a:fabric.test")
        let pins = open.session.surface.pins
        let outcome = await open.scene.settled { await pins.unpin(event, in: Self.room) }
        let write = outcome == .recorded ? await open.scene.transport.firstWrite(under: Self.pinsPath) : nil
        await open.close()

        // Assert
        #expect(outcome == .recorded)
        #expect(write?.path == Self.pinsPath)
        #expect(try Self.pinned(in: write) == ["$b:fabric.test"])
    }

    /// In a room whose power levels need 50 for state and give the account 0, Pin is refused with the level it lacks,
    /// and nothing is recorded or sent.
    @Test func pinningWithoutPowerSendsNothing() async throws {
        // Arrange
        let power = SceneState(type: "m.room.power_levels", content: #"{"users":{"@alice:fabric.test":100,"@me:fabric.test":0}}"#)
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [power, Self.pins("[]")]]) { scene, account in
            try await scene.sync([SceneMessage.text("$a:fabric.test", in: Self.room, body: "a", at: 1_700_000_100_000)], in: account.key)
            Self.script(scene.transport, before: "[]", after: #"["$a:fabric.test"]"#)
        }
        await open.waitUntilOwned()

        // Act
        let event = try EventId("$a:fabric.test")
        let pins = open.session.surface.pins
        let outcome = await open.scene.settled { await pins.pin(event, in: Self.room) }
        let edits = try await open.scene.intentStates("sync.sharedDocumentEdit", of: open.account.key)
        let writes = open.scene.transport.requests(.put, Self.pinsPath).count
        await open.close()

        // Assert
        guard case .refused(.belowLevel) = outcome else {
            Issue.record("not refused for the level: \(outcome)")
            return
        }
        #expect(edits.isEmpty)
        #expect(writes == 0)
    }

    /// A pinned event the store lacks is unknown; resolving the list fetches it once by ID, the server answers 404
    /// `M_NOT_FOUND`, and the entry is then not displayable.
    @Test func pinnedEventTheServerRefusesIsNotDisplayable() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [Self.pins(#"["$gone:fabric.test"]"#)]]) { scene, _ in
            scene.transport.answer(
                .get, "/_matrix/client/v3/rooms/!room0:fabric.test/event/$gone:fabric.test", status: 404, body: #"{"errcode":"M_NOT_FOUND","error":"no"}"#)
        }
        await open.waitUntilOwned()
        let surfacePins = open.session.surface.pins
        let pins = try await open.scene.settled(throwing: { try await surfacePins.pins(of: Self.room) })

        // Act
        let resolution = await open.scene.settled { await surfacePins.resolve(pins) }
        let fetches = open.scene.transport.count(.get, "/_matrix/client/v3/rooms/!room0:fabric.test/event/$gone:fabric.test")
        await open.close()

        // Assert
        #expect(pins.entries.map(\.standing) == [.unknown])
        guard case .read(let resolved) = resolution else {
            Issue.record("unreadable")
            return
        }
        #expect(resolved.entries.map(\.standing) == [.notDisplayable(.notVisible)])
        #expect(fetches == 1)
    }

    /// R130's path end to end: the server's `/sync` invites the account to the server-notices room, and while invited
    /// there is no active notice; the window's own Accept sends the join, and from the moment that `POST` starts the
    /// server's `/sync` brings the room joined, tagged `m.server_notice`, with a usage-limit notice in its timeline and
    /// pinned in its state. Once the store holds the notice, the window's active notices hold it with its members.
    @Test func noticesRoomInviteJoinedThroughTheWindowShowsItsPinnedNotice() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.transport.answer(.get, Self.syncPath, status: 200, body: Self.noticesInviteSync)
            scene.transport.answer(.post, Self.noticesJoinPath, status: 200, body: #"{"room_id":"!notices:fabric.test"}"#)
            scene.transport.answer(.get, Self.syncPath, status: 200, body: Self.noticesSync(timeline: Self.limitNotice), onceStarted: .post, Self.noticesJoinPath)
        }
        let notices = open.session.serverNotices
        let readers = open.session.surface.readers
        await open.waitUntilOwned()
        let room = Self.noticesRoom
        let invited = await open.scene.committed(feed: open.session.surface.feed) { () async -> Bool? in
            let read = try? await readers.read { snapshot throws(StoreFailure) in
                try RoomFacts(account: AppScene.me).ownMembership(of: room, in: snapshot)
            }
            guard case .known(.invited)? = read?.value else {
                return nil
            }
            return true
        }
        open.session.show(Self.noticesRoom, anchor: .liveEnd, thread: .main)
        await open.scene.settle { open.window.pane.standingBar?.shown.buttons == [.accept, .decline] }
        let whileInvited = try await readers.read { snapshot throws(StoreFailure) in
            try ActiveServerNoticesReading(plaintext: DecryptedRelationPlaintext()).read(in: snapshot)
        }.value
        let shownWhileInvited = notices.current

        // Act
        open.window.pane.standingBar?.accept(nil)
        _ = await open.scene.committed(feed: open.session.surface.feed) { () async -> Bool? in
            let read = try? await readers.read { snapshot throws(StoreFailure) in
                try ActiveServerNoticesReading(plaintext: DecryptedRelationPlaintext()).read(in: snapshot)
            }
            return read.flatMap { $0.value.notices.isEmpty ? nil : true }
        }
        await open.scene.settle { !notices.current.notices.isEmpty }
        let current = notices.current
        let joins = open.scene.transport.count(.post, Self.noticesJoinPath)
        await open.close()

        // Assert
        #expect(invited == true)
        #expect(whileInvited == .none)
        #expect(shownWhileInvited == .none)
        #expect(joins == 1)
        #expect(current.notices == [Self.activeLimitNotice])
    }

    /// The server's `/sync` brings the notices room joined and tagged, pinning a notice its timeline lacks: the window's
    /// notices watcher fetches that pin by ID through the account's event loader, once, and shows it as active.
    ///
    /// The watcher reads again only after the fetches of its previous read ended, so once it has seen the pin missing, a
    /// second `/sync` that pins a notice it carries in its timeline ends the wait whether or not the fetch happened: the
    /// first read that shows the second notice shows the first one too exactly when the fetch stored it.
    @Test func pinnedNoticeMissingFromTheTimelineIsFetchedOnceAndShown() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.transport.answer(.get, Self.syncPath, status: 200, body: Self.noticesSync(timeline: Self.welcomeMessage))
            scene.transport.answer(.get, Self.limitEventPath, status: 200, body: Self.limitEventJSON)
        }
        let notices = open.session.serverNotices
        let second = try EventId("$second:fabric.test")
        await open.scene.settle { !notices.current.missing.isEmpty || !notices.current.notices.isEmpty }

        // Act
        open.scene.transport.answer(.get, Self.syncPath, status: 200, body: Self.secondNoticeSync)
        await open.scene.settle { notices.current.notices.contains { $0.event == second } }
        let current = notices.current
        let fetches = open.scene.transport.count(.get, Self.limitEventPath)
        await open.close()

        // Assert
        #expect(current.notices.map(\.event) == [try EventId("$limit:fabric.test"), second])
        #expect(current.notices.first == Self.activeLimitNotice)
        #expect(current.missing.isEmpty)
        #expect(fetches == 1)
    }

    /// The notices room pins a notice whose fetch by ID the server never answers, so the request stays held. A later
    /// `/sync` pins a second notice its timeline carries: the watcher shows it while the first fetch is still held,
    /// because no read waits on a fetch. Before the fix the watcher awaited each fetch inside its read loop, so the held
    /// request kept it from ever reading the second notice (the failure of develop 995b2b89a's full check).
    @Test func aHeldFetchOfOneMissingPinDoesNotHoldBackTheNextNotice() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.transport.answer(.get, Self.syncPath, status: 200, body: Self.noticesSync(timeline: Self.welcomeMessage))
        }
        let notices = open.session.serverNotices
        let second = try EventId("$second:fabric.test")
        await open.scene.settle { open.scene.transport.count(.get, Self.limitEventPath) == 1 }

        // Act
        open.scene.transport.answer(.get, Self.syncPath, status: 200, body: Self.secondNoticeSync)
        await open.scene.settle { notices.current.notices.contains { $0.event == second } }
        let current = notices.current
        let fetches = open.scene.transport.count(.get, Self.limitEventPath)
        await open.close()

        // Assert
        #expect(current.notices.map(\.event) == [second])
        #expect(current.missing.map(\.event) == [try EventId("$limit:fabric.test")])
        #expect(fetches == 1)
    }

    /// The fetch of a pinned notice the store lacks fails (503). The watcher does not leave it missing for good: once the
    /// best-effort backoff has passed on the process's clock it asks again, the server now answers, and the notice shows,
    /// after a handful of requests, never a flood. Before the fix the failed fetch's commit brought one more read whose
    /// fetch the loader answered from its retry instant, without a request or a commit, and nothing ever asked again.
    @Test func aFailedFetchOfAMissingPinIsTriedAgainAtTheBackoff() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.transport.answer(.get, Self.syncPath, status: 200, body: Self.noticesSync(timeline: Self.welcomeMessage))
            scene.transport.answer(.get, Self.limitEventPath, status: 503, body: #"{"errcode":"M_UNKNOWN","error":"busy"}"#)
        }
        let notices = open.session.serverNotices
        await open.scene.settle { open.scene.transport.count(.get, Self.limitEventPath) >= 1 }
        _ = await open.scene.rest()
        let whileFailing = notices.current
        let failedRequests = open.scene.transport.count(.get, Self.limitEventPath)

        // Act
        open.scene.transport.answer(.get, Self.limitEventPath, status: 200, body: Self.limitEventJSON)
        var advanced = 0
        while notices.current.notices.isEmpty, advanced < 8 {
            await open.scene.time.advance(by: .seconds(2))
            _ = await open.scene.rest()
            advanced += 1
        }
        let current = notices.current
        let requests = open.scene.transport.count(.get, Self.limitEventPath)
        await open.close()

        // Assert
        #expect(whileFailing.notices.isEmpty)
        #expect(whileFailing.missing.map(\.event) == [try EventId("$limit:fabric.test")])
        #expect(current.notices == [Self.activeLimitNotice])
        #expect(current.missing.isEmpty)
        #expect(requests > failedRequests)
        #expect(requests <= failedRequests + 3, "\(requests) requests after \(failedRequests) failed ones")
    }

    /// Power levels giving the account 50, the state default the pinned list needs.
    static let moderator = SceneState(type: "m.room.power_levels", content: #"{"users":{"@alice:fabric.test":100,"@me:fabric.test":50}}"#)

    /// The `m.room.pinned_events` state of a scene room pinning `list` (a JSON array text).
    static func pins(_ list: String) -> SceneState {
        SceneState(type: "m.room.pinned_events", content: #"{"pinned":\#(list)}"#)
    }

    /// Scripts the server: an empty `/sync`, so the account is online, and the room's pinned list, `before` until the
    /// write starts and `after` from then on; the write succeeds.
    static func script(_ transport: CountingTransport, before: String, after: String) {
        transport.answer(.get, "/_matrix/client/v3/sync", status: 200, body: #"{"next_batch":"s-pins"}"#)
        transport.answer(.get, pinsPath, status: 200, body: #"{"pinned":\#(before)}"#)
        transport.answer(.put, pinsPath, status: 200, body: #"{"event_id":"$pins-written:fabric.test"}"#)
        transport.answer(.get, pinsPath, status: 200, body: #"{"pinned":\#(after)}"#, onceStarted: .put, pinsPath)
    }

    /// The `pinned` list of a write's body, nil without a write.
    static func pinned(in write: StartedWrite?) throws -> [String]? {
        guard let write else {
            return nil
        }
        return try JSONDocument.parse(write.seen.body).root["pinned"]?.elements().map { try $0.string() }
    }

    /// The `/sync` path.
    static let syncPath = "/_matrix/client/v3/sync"
    /// The server-notices room.
    nonisolated static let noticesRoom = try! RoomId("!notices:fabric.test")
    /// The path of the join the window's Accept sends for the notices room.
    static let noticesJoinPath = "/_matrix/client/v3/join/!notices:fabric.test"
    /// The path of the notice's fetch by ID.
    static let limitEventPath = "/_matrix/client/v3/rooms/!notices:fabric.test/event/$limit:fabric.test"

    /// The content of the usage-limit notice.
    static let limitContent =
        #"{"msgtype":"m.server_notice","body":"Monthly active user limit reached","server_notice_type":"m.server_notice.usage_limit_reached","admin_contact":"mailto:admin@fabric.test","limit_type":"monthly_active_user"}"#

    /// The usage-limit notice as a timeline event.
    static let limitNotice =
        #"{"event_id":"$limit:fabric.test","type":"m.room.message","sender":"@notices:fabric.test","origin_server_ts":1700000000002,"content":\#(limitContent)}"#

    /// The usage-limit notice as `GET /rooms/{roomId}/event/{eventId}` returns it.
    static let limitEventJSON =
        #"{"event_id":"$limit:fabric.test","room_id":"!notices:fabric.test","type":"m.room.message","sender":"@notices:fabric.test","origin_server_ts":1700000000002,"content":\#(limitContent)}"#

    /// An ordinary message of the notices bot, so the joined room's timeline holds something other than the pinned notice.
    static let welcomeMessage =
        #"{"event_id":"$welcome:fabric.test","type":"m.room.message","sender":"@notices:fabric.test","origin_server_ts":1700000000003,"content":{"msgtype":"m.text","body":"Welcome"}}"#

    /// The active notice the usage-limit notice is, with its members.
    static let activeLimitNotice = ActiveServerNotice(
        room: noticesRoom, event: try! EventId("$limit:fabric.test"), body: UserText("Monthly active user limit reached"),
        noticeType: .usageLimitReached, adminContact: "mailto:admin@fabric.test", limitType: .monthlyActiveUser, originServerTimestamp: 1_700_000_000_002)

    /// A later `/sync` answer of the joined notices room: a new pinned list naming the usage-limit notice and a second
    /// notice, which its timeline carries.
    static let secondNoticeSync = #"""
        {"next_batch":"s-second","rooms":{"join":{"!notices:fabric.test":{\#
        "state":{"events":[\#
        {"event_id":"$notices-pins2:fabric.test","type":"m.room.pinned_events","state_key":"","sender":"@notices:fabric.test","origin_server_ts":1700000000010,"content":{"pinned":["$limit:fabric.test","$second:fabric.test"]}}]},\#
        "timeline":{"events":[{"event_id":"$second:fabric.test","type":"m.room.message","sender":"@notices:fabric.test","origin_server_ts":1700000000011,"content":\#(limitContent)}],"limited":false}}}}}
        """#

    /// A `/sync` answer inviting the account to the server-notices room: its stripped name, join rule and the invite.
    static let noticesInviteSync = #"""
        {"next_batch":"s-invite","rooms":{"invite":{"!notices:fabric.test":{"invite_state":{"events":[\#
        {"type":"m.room.name","state_key":"","sender":"@notices:fabric.test","content":{"name":"Server Notices"}},\#
        {"type":"m.room.join_rules","state_key":"","sender":"@notices:fabric.test","content":{"join_rule":"invite"}},\#
        {"type":"m.room.member","state_key":"@me:fabric.test","sender":"@notices:fabric.test","content":{"membership":"invite"}}]}}}}}
        """#

    /// A `/sync` answer joining the server-notices room: its state (create, the members, the list pinning the usage-limit
    /// notice), `timeline` (one event's JSON) and its `m.tag` naming `m.server_notice`.
    static func noticesSync(timeline: String) -> String {
        #"""
        {"next_batch":"s-notices","rooms":{"join":{"!notices:fabric.test":{\#
        "state":{"events":[\#
        {"event_id":"$notices-create:fabric.test","type":"m.room.create","state_key":"","sender":"@notices:fabric.test","origin_server_ts":1700000000000,"content":{"room_version":"11"}},\#
        {"event_id":"$notices-bot:fabric.test","type":"m.room.member","state_key":"@notices:fabric.test","sender":"@notices:fabric.test","origin_server_ts":1700000000000,"content":{"membership":"join"}},\#
        {"event_id":"$notices-me:fabric.test","type":"m.room.member","state_key":"@me:fabric.test","sender":"@me:fabric.test","origin_server_ts":1700000000000,"content":{"membership":"join"}},\#
        {"event_id":"$notices-pins:fabric.test","type":"m.room.pinned_events","state_key":"","sender":"@notices:fabric.test","origin_server_ts":1700000000001,"content":{"pinned":["$limit:fabric.test"]}}]},\#
        "timeline":{"events":[\#(timeline)],"limited":false},\#
        "account_data":{"events":[{"type":"m.tag","content":{"tags":{"m.server_notice":{}}}}]}}}}}
        """#
    }
}
