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
import FabricUI
import Foundation
import Testing

/// Image packs composed into the production window (`image_packs.md`): the account's `m.image_pack.rooms` preferences
/// (`AccountSurface.imagePacks`). Each change is the
/// shared-document edit the owner sends as the whole document with only the named entry changed, and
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
    /// The pack's content.
    nonisolated static let partyContent = #"{"pack":{"display_name":"Party"},"images":{"wave":{"url":"mxc://fabric.test/wave"}}}"#

    /// "Use everywhere" on the party room's pack sends one `PUT` of `m.image_pack.rooms` adding `rooms[party][""] = {}`
    /// beside another room's reference with its reserved object and the document's unknown key; once sync echoes it the
    /// pack is offered in an unrelated room as enabled globally. "Stop using everywhere" then sends the document without
    /// the party room's map, keeping the rest, and the unrelated room no longer offers the pack.
    @Test func usingAPackEverywhereOffersItInOtherRoomsAndStoppingRemovesOnlyItsReference() async throws {
        let before = #"{"rooms":{"!other:fabric.test":{"k":{"x":1}}},"org.example":true}"#
        let enabled = #"{"rooms":{"!other:fabric.test":{"k":{"x":1}},"!room1:fabric.test":{"":{}}},"org.example":true}"#
        let open = try await OpenWindow.launch(rooms: 2, state: [1: [SceneState(type: "m.room.image_pack", content: Self.partyContent)]]) { scene, _ in
            Self.scriptRooms(scene.transport, before: before, after: enabled, batch: "s1")
        }
        await open.waitUntilOwned()
        let surface = open.session.surface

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
        let before = #"{"rooms":{"!room1:fabric.test":{"":{}},"!other:fabric.test":{"k":{}}}}"#
        let after = #"{"rooms":{"!other:fabric.test":{"k":{}}}}"#
        let open = try await OpenWindow.launch(rooms: 2, state: [1: [SceneState(type: "m.room.image_pack", content: Self.partyContent)]]) { scene, account in
            try await scene.leave(Self.party, sender: AppScene.me, reason: nil, in: account.key)
            Self.scriptRooms(scene.transport, before: before, after: after, batch: "s1")
        }
        await open.waitUntilOwned()
        let surface = open.session.surface
        let listed = await Self.references(in: open) { !$0.isEmpty }

        let packs = surface.imagePacks
        let stopped = await open.scene.settled { await packs.stopUsingEverywhere(Self.partyPack) }
        try await Self.untilEditEnds(stopped == .recorded, reading: Self.roomsPath, after: 0, in: open)
        let writes = open.scene.transport.requests(.put, Self.roomsPath)
        let remaining = writes.isEmpty ? nil : await Self.references(in: open) { !$0.contains { $0.id == Self.partyPack } }
        await open.close()

        #expect(listed?.first { $0.id == Self.partyPack }?.resolution == .unresolved(.roomNotJoined))
        #expect(stopped == .recorded)
        #expect(writes.count == 1)
        #expect(try Self.body(writes.first?.body) == (try Self.value(after)))
        #expect(remaining?.map(\.id) == [ImagePackID(room: try RoomId("!other:fabric.test"), stateKey: "k")])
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
        try JSONDocument.parse(Array(text.utf8)).root.value()
    }

    /// A `/sync` answer with next batch `next` whose global account data holds `m.image_pack.rooms` with `rooms` (JSON).
    static func sync(_ next: String, rooms: String) -> String {
        #"{"next_batch":"\#(next)","account_data":{"events":[{"type":"m.image_pack.rooms","content":\#(rooms)}]}}"#
    }
}
