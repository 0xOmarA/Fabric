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
        let outcome = await open.session.surface.pins.pin(try EventId("$b:fabric.test"), in: Self.room)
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
        let outcome = await open.session.surface.pins.unpin(try EventId("$a:fabric.test"), in: Self.room)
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
        let outcome = await open.session.surface.pins.pin(try EventId("$a:fabric.test"), in: Self.room)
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
        let pins = try await open.session.surface.pins.pins(of: Self.room)

        // Act
        let resolution = await open.session.surface.pins.resolve(pins)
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

    /// The server's `/sync` brings the server-notices room joined, tagged `m.server_notice`, with a usage-limit notice
    /// in its timeline and pinned in its state: once the store holds it and the window's watcher has read past that
    /// commit, the window's active notices hold that notice with its members.
    @Test func serverNoticesRoomFromSyncShowsItsPinnedNoticeAsActive() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.transport.answer(.get, "/_matrix/client/v3/sync", status: 200, body: Self.noticesSync)
        }
        let notices = open.session.serverNotices
        let readers = open.session.surface.readers

        // Act
        let stored = await CommitWait.until(feed: open.session.surface.feed) { () async -> StoreVersion? in
            let read = try? await readers.read { snapshot throws(StoreFailure) in
                try ActiveServerNoticesReading(plaintext: DecryptedRelationPlaintext()).read(in: snapshot)
            }
            return read.flatMap { $0.value.notices.isEmpty ? nil : $0.version }
        }
        if let stored {
            await Self.untilObserved { notices.lastRead.covers(stored) }
        }
        let current = notices.current
        await open.close()

        // Assert
        #expect(current.notices == [
            ActiveServerNotice(
                room: try RoomId("!notices:fabric.test"), event: try EventId("$limit:fabric.test"), body: UserText("Monthly active user limit reached"),
                noticeType: .usageLimitReached, adminContact: "mailto:admin@fabric.test", limitType: .monthlyActiveUser)
        ])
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

    /// Returns once `done` holds, woken by the observation callbacks of what it reads.
    static func untilObserved(_ done: @escaping @MainActor () -> Bool) async {
        while !done(), !Task.isCancelled {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                withObservationTracking {
                    _ = done()
                } onChange: {
                    continuation.resume()
                }
            }
        }
    }

    /// A `/sync` answer joining the server-notices room: its state (create, the members, the pinned notice), the notice
    /// in its timeline and its `m.tag` naming `m.server_notice`.
    static let noticesSync = #"""
        {"next_batch":"s-notices","rooms":{"join":{"!notices:fabric.test":{\#
        "state":{"events":[\#
        {"event_id":"$notices-create:fabric.test","type":"m.room.create","state_key":"","sender":"@notices:fabric.test","origin_server_ts":1700000000000,"content":{"room_version":"11"}},\#
        {"event_id":"$notices-bot:fabric.test","type":"m.room.member","state_key":"@notices:fabric.test","sender":"@notices:fabric.test","origin_server_ts":1700000000000,"content":{"membership":"join"}},\#
        {"event_id":"$notices-me:fabric.test","type":"m.room.member","state_key":"@me:fabric.test","sender":"@me:fabric.test","origin_server_ts":1700000000000,"content":{"membership":"join"}},\#
        {"event_id":"$notices-pins:fabric.test","type":"m.room.pinned_events","state_key":"","sender":"@notices:fabric.test","origin_server_ts":1700000000001,"content":{"pinned":["$limit:fabric.test"]}}]},\#
        "timeline":{"events":[{"event_id":"$limit:fabric.test","type":"m.room.message","sender":"@notices:fabric.test","origin_server_ts":1700000000002,\#
        "content":{"msgtype":"m.server_notice","body":"Monthly active user limit reached","server_notice_type":"m.server_notice.usage_limit_reached",\#
        "admin_contact":"mailto:admin@fabric.test","limit_type":"monthly_active_user"}}],"limited":false},\#
        "account_data":{"events":[{"type":"m.tag","content":{"tags":{"m.server_notice":{}}}}]}}}}}
        """#
}
