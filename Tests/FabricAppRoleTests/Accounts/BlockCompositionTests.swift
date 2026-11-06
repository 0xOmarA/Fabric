import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Testing

/// Block and Unblock composed into the production window (`AccountSurface.ignoredUsers`; `ignore_users.md`, DESIGN 3.13
/// and 3.24): blocking records the shared-document edit of `m.ignored_user_list` that the owner sends as the whole
/// document with the user added and every other entry kept, unblocking sends it with only that user removed, the
/// surface's list reads the server's document once sync echoes it, and the room list stops previewing a blocked
/// sender's message. Weaker oracle: the homeserver's answers are scripted as a spec-following server sends them, each
/// switching to the state after the write once the write's `PUT` starts.
///
/// No wait has a clock or a time limit: a test waits for the write's request on the wire (`firstWrite(under:)`), then for
/// the store's copy of the echoed list at the account's commits (`CommitWait`), and for the edit's intent to have no live
/// row, so the count of writes is final when it is read; the live room-list row is waited for only until it shows the
/// summary the store holds, so a wrong summary fails an assertion rather than leaving a wait open.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct BlockCompositionTests {
    /// The account-data path of the ignore list, as the wire sees it.
    nonisolated static let listPath = "/_matrix/client/v3/user/@me:fabric.test/account_data/m.ignored_user_list"
    /// The path of every `/sync` request.
    nonisolated static let syncPath = "/_matrix/client/v3/sync"
    /// A user already on the list.
    nonisolated static let ann = try! UserId("@a:fabric.test")
    /// The user the tests block and unblock.
    nonisolated static let ben = try! UserId("@b:fabric.test")

    /// Blocking Ben through the window sends one `PUT` of the list holding Ann and Ben, each mapped to `{}`, and the
    /// document's unknown key; once sync echoes it the surface lists both and says Ben is blocked.
    @Test func blockingThroughTheWindowWritesTheIgnoreListAndKeepsOtherEntries() async throws {
        // Arrange
        let before = #"{"ignored_users":{"@a:fabric.test":{}},"x.custom":1}"#
        let after = #"{"ignored_users":{"@a:fabric.test":{},"@b:fabric.test":{}},"x.custom":1}"#
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in Self.script(scene.transport, before: before, after: after) }
        await open.waitUntilOwned()

        // Act
        let outcome = await open.scene.settled { await open.session.surface.ignoredUsers.ignore(Self.ben, capabilities: .member) }
        let write = await open.scene.transport.firstWrite(under: Self.listPath)
        let listed = try await Self.listed(in: open, afterEchoOf: write) { $0.contains(Self.ben) }
        let blocked = try await open.session.surface.ignoredUsers.isIgnored(Self.ben)
        let puts = open.scene.transport.requests(.put, Self.listPath).count
        await open.close()

        // Assert
        #expect(outcome == .recorded)
        #expect(write?.path == Self.listPath)
        #expect(try Self.body(of: write) == (try Self.value(after)))
        #expect(listed == [Self.ann, Self.ben])
        #expect(blocked)
        #expect(puts == 1)
    }

    /// Unblocking Ben sends the list without Ben and with Ann and the unknown key kept; the surface then lists Ann only.
    @Test func unblockingRemovesOnlyThatUser() async throws {
        // Arrange
        let before = #"{"ignored_users":{"@a:fabric.test":{},"@b:fabric.test":{}},"x.custom":1}"#
        let after = #"{"ignored_users":{"@a:fabric.test":{}},"x.custom":1}"#
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in Self.script(scene.transport, before: before, after: after) }
        await open.waitUntilOwned()
        _ = await open.scene.committed(feed: open.session.surface.feed) { () async -> Bool? in
            (try? await open.session.surface.ignoredUsers.isIgnored(Self.ben)) == true ? true : nil
        }

        // Act
        let outcome = await open.scene.settled { await open.session.surface.ignoredUsers.unignore(Self.ben, capabilities: .member) }
        let write = await open.scene.transport.firstWrite(under: Self.listPath)
        let listed = try await Self.listed(in: open, afterEchoOf: write) { !$0.contains(Self.ben) }
        await open.close()

        // Assert
        #expect(outcome == .recorded)
        #expect(try Self.body(of: write) == (try Self.value(after)))
        #expect(listed == [Self.ann])
    }

    /// Blocking the account's own user, and blocking as a guest (account data is not among a guest's requests), records
    /// nothing: no edit intent exists and no write is sent.
    @Test func blockingYourselfSendsNothing() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            Self.script(scene.transport, before: #"{"ignored_users":{}}"#, after: #"{"ignored_users":{}}"#)
        }
        await open.waitUntilOwned()
        let guest = AccountCapabilities(access: .guest, versions: .unknown(.notYetLoaded))

        // Act
        let own = await open.scene.settled { await open.session.surface.ignoredUsers.ignore(AppScene.me, capabilities: .member) }
        let asGuest = await open.scene.settled { await open.session.surface.ignoredUsers.ignore(Self.ben, capabilities: guest) }
        let kinds = try await open.scene.intentKinds(of: open.account.key)
        let writes = open.scene.transport.requests(.put, Self.listPath)
        await open.close()

        // Assert
        #expect(own == .refusedOwnUser)
        #expect(asGuest == .needsFullAccount)
        #expect(!kinds.contains("sync.sharedDocumentEdit"))
        #expect(writes.isEmpty)
    }

    /// The room list's row of a room whose newest message is Alice's previews it; once Alice is blocked and sync echoes
    /// the list, the live row previews the account's own earlier message instead (DC 10.3).
    @Test func blockingTheNewestSenderTakesTheirMessageOutOfTheRoomListPreview() async throws {
        // Arrange
        let room = try RoomId("!room0:fabric.test")
        let mine = SceneMessage.ownText("$mine:fabric.test", in: room, body: "my message", at: 1_700_000_100_000)
        let hers = SceneMessage.text("$hers:fabric.test", in: room, body: "her message", at: 1_700_000_200_000)
        let open = try await OpenWindow.launch(rooms: 1, extra: [mine, hers]) { scene, _ in
            Self.script(scene.transport, before: #"{"ignored_users":{}}"#, after: #"{"ignored_users":{"@alice:fabric.test":{}}}"#)
        }
        await open.waitUntilOwned()
        await open.scene.settle { Self.preview(of: room, in: open) == .text(UserText("her message")) }
        let shown = Self.preview(of: room, in: open)

        // Act
        let outcome = await open.scene.settled { await open.session.surface.ignoredUsers.ignore(AppScene.alice, capabilities: .member) }
        let write = await open.scene.transport.firstWrite(under: Self.listPath)
        _ = try await Self.listed(in: open, afterEchoOf: write) { $0.contains(AppScene.alice) }
        let stored = try await Self.storedPreview(of: room, in: open)
        await open.scene.settle { Self.preview(of: room, in: open) == stored }
        let blocked = Self.preview(of: room, in: open)
        await open.close()

        // Assert
        #expect(shown == .text(UserText("her message")))
        #expect(outcome == .recorded)
        #expect(blocked == .text(UserText("my message")))
    }

    /// Scripts the list `before` until the edit's `PUT` starts and `after` from then on, in its own reads and in sync.
    static func script(_ transport: CountingTransport, before: String, after: String) {
        transport.answer(.get, syncPath, status: 200, body: sync("s1", list: before))
        transport.answer(.get, listPath, status: 200, body: before)
        transport.answer(.put, listPath, status: 200, body: "{}")
        transport.answer(.get, listPath, status: 200, body: after, onceStarted: .put, listPath)
        transport.answer(.get, syncPath, status: 200, body: sync("s2", list: after), onceStarted: .put, listPath)
    }

    /// The surface's list once the store holds a list satisfying `done` and no shared-document edit is still at work,
    /// when `write` is the expected `PUT`; `nil` without waiting when the write went elsewhere or none was seen.
    static func listed(in open: OpenWindow, afterEchoOf write: StartedWrite?, until done: @escaping @Sendable ([UserId]) -> Bool) async throws
        -> [UserId]?
    {
        guard write?.path == listPath else {
            return nil
        }
        let backend = open.session.surface.ignoredUsers
        let list = await open.scene.committed(feed: open.session.surface.feed) { () async -> [UserId]? in
            guard let list = try? await backend.list(), done(list) else {
                return nil
            }
            return list
        }
        _ = try await open.scene.waitForIntentStates("sync.sharedDocumentEdit", of: open.account.key, feed: open.session.surface.feed) { states in
            !states.contains { RoomNotificationsCompositionTests.liveIntentStates.contains($0) }
        }
        return list
    }

    /// The preview of `room` the store's summary holds now, as the room list shows a text preview; the live row is
    /// waited for until it shows this, so a wrong summary fails the assertion instead of a wait.
    static func storedPreview(of room: RoomId, in open: OpenWindow) async throws -> RoomPreview? {
        try await open.session.surface.readers.read { snapshot throws(StoreFailure) -> RoomPreview? in
            guard case .summarised(let summary) = try RoomSummaryRead.summary(of: room, in: snapshot), case .text(let text) = summary.preview else {
                return nil
            }
            return .text(text)
        }.value
    }

    /// The live room list's preview of `room`.
    static func preview(of room: RoomId, in open: OpenWindow) -> RoomPreview? {
        open.session.listModel.content.items.first { $0.id == room }?.preview
    }

    /// The JSON body of `write`.
    static func body(of write: StartedWrite?) throws -> JSONValue? {
        guard let write else {
            return nil
        }
        return try JSONDocument.parse(write.seen.body).root.value()
    }

    /// The value of a JSON text.
    static func value(_ text: String) throws -> JSONValue {
        try JSONDocument.parse(Array(text.utf8)).root.value()
    }

    /// A `/sync` answer with next batch `next` whose global account data is the ignore list `list` (JSON text).
    static func sync(_ next: String, list: String) -> String {
        #"{"next_batch":"\#(next)","account_data":{"events":[{"type":"m.ignored_user_list","content":\#(list)}]}}"#
    }
}
