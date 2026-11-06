import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Testing

/// Image packs composed into the production window (`image_packs.md`): the account's `m.image_pack.rooms` preferences
/// (`AccountSurface.imagePacks`) and the pack editor with its upload (`AccountSurface.packEditor`). Each change is the
/// shared-document edit the owner sends as the whole document or state event with only the named entry changed, and
/// the store's pack read (`ImagePacks.available`) shows the server's echo. Weaker oracle: the homeserver's answers are
/// scripted as a spec-following server sends them, each switching to the state after a write once that write's `PUT`
/// starts.
///
/// No wait has a time limit, and none waits for what a wrong outcome cannot produce: after each recorded change a test
/// waits for the edit's first read of the document on the wire, which every edit sends, then for the edit intents to
/// have no live row (`untilEditEnds`), which every edit reaches whether it wrote or its merge found the effect already
/// there; it then reads the writes the wire saw, and waits for the store's echo only of a write that was sent. Every wait
/// is a `settle` of the scene, so a backoff the edit needs passes on the scene's clock when nothing else can happen.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ImagePackCompositionTests {
    /// The account-data path of the enabled packs, as the wire sees it.
    nonisolated static let roomsPath = "/_matrix/client/v3/user/@me:fabric.test/account_data/m.image_pack.rooms"
    /// The path of every `/sync` request.
    nonisolated static let syncPath = "/_matrix/client/v3/sync"
    /// The room the tests read packs in, which defines none.
    nonisolated static let home = try! RoomId("!room0:fabric.test")
    /// The room whose pack is enabled everywhere.
    nonisolated static let party = try! RoomId("!room1:fabric.test")
    /// The pack of `party`, under the empty state key.
    nonisolated static let partyPack = ImagePackID(room: party, stateKey: "")
    /// The content URI the scripted media repository gives the upload.
    nonisolated static let uploaded = "mxc:" + "//fabric.test/upload1"
    /// The answer of `POST /media/v1/create`.
    nonisolated static let created = #"{"content_uri":"\#(uploaded)"}"#
    /// The pack's content.
    nonisolated static let partyContent = #"{"pack":{"display_name":"Party"},"images":{"wave":{"url":"mxc://fabric.test/wave"}}}"#

    /// "Use everywhere" on the party room's pack sends one `PUT` of `m.image_pack.rooms` adding `rooms[party][""] = {}`
    /// beside another room's reference with its reserved object and the document's unknown key; once sync echoes it the
    /// pack is offered in an unrelated room as enabled globally. "Stop using everywhere" then sends the document without
    /// the party room's map, keeping the rest, and the unrelated room no longer offers the pack.
    @Test func usingAPackEverywhereOffersItInOtherRoomsAndStoppingRemovesOnlyItsReference() async throws {
        // Arrange
        let before = #"{"rooms":{"!other:fabric.test":{"k":{"x":1}}},"org.example":true}"#
        let enabled = #"{"rooms":{"!other:fabric.test":{"k":{"x":1}},"!room1:fabric.test":{"":{}}},"org.example":true}"#
        let open = try await OpenWindow.launch(rooms: 2, state: [1: [SceneState(type: "m.room.image_pack", content: Self.partyContent)]]) { scene, _ in
            Self.scriptRooms(scene.transport, before: before, after: enabled, batch: "s1")
        }
        await open.waitUntilOwned()
        let surface = open.session.surface

        // Act
        let packs = surface.imagePacks
        let used = await open.scene.settled { await packs.useEverywhere(Self.partyPack) }
        try await Self.untilEditEnds(used == .recorded, reading: Self.roomsPath, after: 0, in: open)
        let enable = open.scene.transport.requests(.put, Self.roomsPath).first
        let offered = enable == nil ? nil : await Self.offered(in: open) { $0.contains { $0.id == Self.partyPack && $0.source == .enabledGlobally } }
        let everywhere = try await open.scene.settled(throwing: { try await packs.isUsedEverywhere(Self.partyPack) })
        Self.scriptRooms(open.scene.transport, before: enabled, after: before, batch: "s3", trigger: true)
        let reads = open.scene.transport.requests(.get, under: Self.roomsPath).count
        let stopped = await open.scene.settled { await packs.stopUsingEverywhere(Self.partyPack) }
        try await Self.untilEditEnds(stopped == .recorded, reading: Self.roomsPath, after: reads, in: open)
        let writes = open.scene.transport.requests(.put, Self.roomsPath)
        let disable = writes.dropFirst().last
        let withdrawn = disable == nil ? nil : await Self.offered(in: open) { !$0.contains { $0.id == Self.partyPack } }
        let notEverywhere = try await open.scene.settled(throwing: { try await packs.isUsedEverywhere(Self.partyPack) })
        await open.close()

        // Assert
        #expect(used == .recorded)
        #expect(stopped == .recorded)
        #expect(writes.count == 2)
        #expect(try Self.body(enable?.body) == (try Self.value(enabled)))
        #expect(offered?.map(\.source) == [.enabledGlobally])
        #expect(everywhere)
        #expect(try Self.body(disable?.body) == (try Self.value(before)))
        #expect(withdrawn?.isEmpty == true)
        #expect(!notEverywhere)
    }

    /// A reference to a room the account has left is listed as unresolved, and "Stop using everywhere" on it sends the
    /// document without it, although the store does not follow that room any more.
    @Test func stoppingAPackOfALeftRoomRemovesItsUnresolvedReference() async throws {
        // Arrange
        let before = #"{"rooms":{"!room1:fabric.test":{"":{}},"!other:fabric.test":{"k":{}}}}"#
        let after = #"{"rooms":{"!other:fabric.test":{"k":{}}}}"#
        let open = try await OpenWindow.launch(rooms: 2, state: [1: [SceneState(type: "m.room.image_pack", content: Self.partyContent)]]) { scene, account in
            try await scene.leave(Self.party, sender: AppScene.me, reason: nil, in: account.key)
            Self.scriptRooms(scene.transport, before: before, after: after, batch: "s1")
        }
        await open.waitUntilOwned()
        let surface = open.session.surface
        let listed = await Self.references(in: open) { !$0.isEmpty }

        // Act
        let packs = surface.imagePacks
        let stopped = await open.scene.settled { await packs.stopUsingEverywhere(Self.partyPack) }
        try await Self.untilEditEnds(stopped == .recorded, reading: Self.roomsPath, after: 0, in: open)
        let writes = open.scene.transport.requests(.put, Self.roomsPath)
        let remaining = writes.isEmpty ? nil : await Self.references(in: open) { !$0.contains { $0.id == Self.partyPack } }
        await open.close()

        // Assert
        #expect(listed?.first { $0.id == Self.partyPack }?.resolution == .unresolved(.roomNotJoined))
        #expect(stopped == .recorded)
        #expect(writes.count == 1)
        #expect(try Self.body(writes.first?.body) == (try Self.value(after)))
        #expect(remaining?.map(\.id) == [ImagePackID(room: try RoomId("!other:fabric.test"), stateKey: "k")])
    }

    /// The pack editor creates a pack in a room the account administers (the server stores the state event the edit
    /// `PUT`s), then uploads a picked file (`POST /media/v1/create`, `PUT /upload/{server}/{mediaId}`) and adds it under
    /// its shortcode; once sync echoes the event, the room's packs read back the new pack with the uploaded image.
    @Test func creatingAPackAndAddingAnUploadedImageShowsItInTheRoomsPacks() async throws {
        // Arrange
        let packPath = "/_matrix/client/v3/rooms/!room0:fabric.test/state/m.room.image_pack/party"
        let created = #"{"images":{},"pack":{"display_name":"Party"}}"#
        let filled = #"{"images":{"wave":{"url":"mxc:@fabric.test/upload1","body":"Wave"}},"pack":{"display_name":"Party"}}"#
        let power = SceneState(type: "m.room.power_levels", content: #"{"users":{"@me:fabric.test":100,"@alice:fabric.test":100}}"#)
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [power]]) { scene, _ in
            scene.transport.answer(.get, Self.syncPath, status: 200, body: #"{"next_batch":"s1"}"#)
            scene.transport.answer(.get, packPath, status: 404, body: #"{"errcode":"M_NOT_FOUND","error":"no such state"}"#)
            Self.scriptPack(scene.transport, path: packPath, after: created, batch: "s2")
        }
        await open.waitUntilOwned()
        let surface = open.session.surface
        let file = try TestScratch.newFolder(named: "pack-image").appending(path: "wave.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: file)
        let pack = ImagePackID(room: Self.home, stateKey: "party")

        // Act
        let editor = surface.packEditor
        let creation = await open.scene.settled { await editor.create(in: Self.home, displayName: "Party", avatar: nil, usage: nil) }
        try await Self.untilEditEnds(creation == .recorded(pack, warnings: []), reading: packPath, after: 0, in: open)
        let createWrite = open.scene.transport.requests(.put, packPath).first
        if createWrite != nil {
            _ = await Self.offered(in: open) { $0.contains { $0.id.stateKey == "party" } }
        }
        open.scene.transport.answer(.post, "/_matrix/media/v1/create", status: 200, body: Self.created)
        open.scene.transport.answer(.put, "/_matrix/media/v3/upload/fabric.test/upload1", status: 200, body: "{}")
        Self.scriptPack(open.scene.transport, path: packPath, after: filled, batch: "s3")
        let info = MediaInfo(size: .valid(try PixelSize(width: 256, height: 256)))
        let reads = open.scene.transport.requests(.get, under: packPath).count
        let staged = StagedFile(url: file, byteCount: 4, contentType: "image/png")
        let addition = await open.scene.settled { await editor.uploadAndAdd(staged, as: "wave", body: "Wave", info: info, to: pack) }
        try await Self.untilEditEnds(addition == .recorded(pack, warnings: []), reading: packPath, after: reads, in: open)
        let addWrite = open.scene.transport.requests(.put, packPath).dropFirst().last
        let shown = addWrite == nil ? nil : await Self.offered(in: open) { $0.contains { $0.id == pack && !$0.images.isEmpty } }
        let uploads = open.scene.transport.requests(.put, "/_matrix/media/v3/upload/fabric.test/upload1")
        await open.close()

        // Assert
        #expect(creation == .recorded(pack, warnings: []))
        #expect(try Self.body(createWrite?.body) == (try Self.value(created)))
        #expect(addition == .recorded(pack, warnings: []))
        #expect(uploads.count == 1)
        #expect(try Self.body(addWrite?.body) == (try Self.value(#"{"images":{"wave":{"url":"mxc:@fabric.test/upload1","body":"Wave","info":{"w":256,"h":256}}},"pack":{"display_name":"Party"}}"#)))
        #expect(shown?.first { $0.id == pack }?.images.map(\.url) == [try MxcUri(Self.uploaded)])
        #expect(shown?.first { $0.id == pack }?.name == .declared(UserText("Party")))
    }

    /// Scripts `m.image_pack.rooms` as `before` until the next edit's `PUT` starts and `after` from then on, in its reads
    /// and in sync (next batch `batch` before the write, the one after it once the write started); `trigger` scripts
    /// only what the write changes, for a second write after the first.
    static func scriptRooms(_ transport: HeldTransport, before: String, after: String, batch: String, trigger: Bool = false) {
        if !trigger {
            transport.answer(.get, syncPath, status: 200, body: sync(batch, rooms: before))
            transport.answer(.get, roomsPath, status: 200, body: before)
            transport.answer(.put, roomsPath, status: 200, body: "{}")
        }
        transport.answer(.get, roomsPath, status: 200, body: after, onceStarted: .put, roomsPath)
        transport.answer(.get, syncPath, status: 200, body: sync(batch + "-after", rooms: after), onceStarted: .put, roomsPath)
    }

    /// Scripts the pack event at `path` as `after` once the next edit's `PUT` of it starts, in its reads and in sync.
    static func scriptPack(_ transport: HeldTransport, path: String, after: String, batch: String) {
        transport.answer(.put, path, status: 200, body: #"{"event_id":"$pack-\#(batch)"}"#)
        transport.answer(.get, path, status: 200, body: after.withMxcScheme, onceStarted: .put, path)
        let event = #"{"event_id":"$pack-\#(batch)","type":"m.room.image_pack","state_key":"party","sender":"@me:fabric.test","origin_server_ts":1700000500000,"content":\#(after.withMxcScheme)}"#
        transport.answer(
            .get, syncPath, status: 200, body: #"{"next_batch":"\#(batch)","rooms":{"join":{"!room0:fabric.test":{"state":{"events":[\#(event)]}}}}}"#,
            onceStarted: .put, path)
    }

    /// The packs `home` offers once they satisfy `done`, read at every event of the scene until they do (the scene
    /// fails the wait, or moves its clock, when it rests short of it).
    static func offered(in open: OpenWindow, until done: @escaping @Sendable ([ImagePack]) -> Bool) async -> [ImagePack]? {
        let readers = open.session.surface.readers
        var found: [ImagePack]?
        await open.scene.settle(untilAsync: {
            let packs = try? await readers.read({ snapshot throws(StoreFailure) in try ImagePacks.available(in: home, in: snapshot).packs }).value
            found = packs.flatMap { done($0) ? $0 : nil }
            return found != nil
        })
        return found
    }

    /// The references of the account's `m.image_pack.rooms` once they satisfy `done`, read at every event of the scene
    /// until they do.
    static func references(in open: OpenWindow, until done: @escaping @Sendable ([ImagePackReference]) -> Bool) async -> [ImagePackReference]? {
        let surface = open.session.surface
        var found: [ImagePackReference]?
        await open.scene.settle(untilAsync: {
            let references = try? await surface.imagePacks.references()
            found = references.flatMap { done($0) ? $0 : nil }
            return found != nil
        })
        return found
    }

    /// Returns once the edit an action just recorded has ended, or at once when the action recorded none. Every
    /// shared-document edit first reads the document's latest copy (`fetchLatest`) whatever it then finds, so once the
    /// GET of `path` after the `reads` already seen has started, the edit's intent exists and the wait for no live edit
    /// cannot end before it; that wait ends whether the edit wrote or found its effect already there.
    static func untilEditEnds(_ recorded: Bool, reading path: String, after reads: Int, in open: OpenWindow) async throws {
        guard recorded else {
            return
        }
        await open.scene.settle { open.scene.transport.requests(.get, under: path).count >= reads + 1 }
        try await untilEditsEnd(in: open)
    }

    /// Returns once no shared-document edit of the account is still at work.
    static func untilEditsEnd(in open: OpenWindow) async throws {
        _ = try await open.scene.waitForIntentStates("sync.sharedDocumentEdit", of: open.account.key, feed: open.session.surface.feed) { states in
            !states.contains { RoomNotificationsCompositionTests.liveIntentStates.contains($0) }
        }
    }

    /// The JSON value of a request body.
    static func body(_ bytes: [UInt8]?) throws -> JSONValue? {
        try bytes.map { try JSONDocument.parse($0).root.value() }
    }

    /// The value of a JSON text.
    static func value(_ text: String) throws -> JSONValue {
        try JSONDocument.parse(Array(text.withMxcScheme.utf8)).root.value()
    }

    /// A `/sync` answer with next batch `next` whose global account data holds `m.image_pack.rooms` with `rooms` (JSON).
    static func sync(_ next: String, rooms: String) -> String {
        #"{"next_batch":"\#(next)","account_data":{"events":[{"type":"m.image_pack.rooms","content":\#(rooms)}]}}"#
    }
}

/// Test JSON written with `mxc:@` for the `mxc://` scheme, so a test body holds no `//` that reads as a comment.
extension String {
    /// The text with every `mxc:@` spelled `mxc://`.
    fileprivate var withMxcScheme: String {
        replacingOccurrences(of: "mxc:@", with: "mxc:" + "//")
    }
}
