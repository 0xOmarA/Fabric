import FabricCore
import FabricPresentation
import FabricRichText
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// Server notices in the timeline (DC 9.9; spec `server_notices.md`): an `m.server_notice` message shows with the
/// server-notice style only in the room tagged `m.server_notice`; anywhere else clients must ignore it, so the row
/// is hidden and an edit into one is ignored; tagging an open room shows its notices.
@MainActor
@Suite(.scratchDirectory, .timeLimit(.minutes(1)))
struct ServerNoticeTimelineTests {
    /// The room tagged `m.server_notice`.
    static let notices = try! RoomId("!notices:example.org")
    /// A room without the tag.
    static let group = try! RoomId("!group:example.org")
    /// The content of a server notice.
    static let notice = #"{"msgtype":"m.server_notice","body":"Usage limit reached","server_notice_type":"m.server_notice.usage_limit_reached"}"#

    /// The same server notice in both rooms: the tagged room shows it as a message with the server-notice style,
    /// the untagged room shows Alice's text message and no row for the notice.
    @Test func serverNoticeShowsOnlyInTheTaggedNoticeRoom() async throws {
        // Arrange
        let store = try await Self.prepared()
        try await store.sync([
            TestMessage("$real", in: Self.notices, from: PresentationStore.alice, content: Self.notice, at: 1_700_000_100_000),
            TestMessage("$text", in: Self.group, body: "hello", at: 1_700_000_100_000),
            TestMessage("$spoof", in: Self.group, from: PresentationStore.alice, content: Self.notice, at: 1_700_000_200_000),
        ])
        let frames = TestFrames()

        // Act
        let tagged = TimelineModel(context: store.timelineContext(frames: frames), room: Self.notices, thread: .main)
        let untagged = TimelineModel(context: store.timelineContext(frames: frames), room: Self.group, thread: .main)
        await frames.run { tagged.statistics.applications == 1 && untagged.statistics.applications == 1 }
        let taggedStyles = Self.styles(of: tagged)
        let untaggedStyles = Self.styles(of: untagged)

        // Assert
        #expect(taggedStyles == [try EventId("$real"): .serverNotice])
        #expect(untaggedStyles == [try EventId("$text"): .text])
        await store.release()
    }

    /// Alice's text message edited into a server notice in the untagged room keeps its own content and style: the
    /// edit is ignored.
    @Test func editIntoServerNoticeOutsideTheNoticeRoomIsIgnored() async throws {
        // Arrange
        let store = try await Self.prepared()
        let edit = #"{"msgtype":"m.text","body":"* Usage limit reached","m.new_content":\#(Self.notice),"m.relates_to":{"rel_type":"m.replace","event_id":"$text"}}"#
        try await store.sync([
            TestMessage("$text", in: Self.group, body: "hello", at: 1_700_000_100_000),
            TestMessage("$edit", in: Self.group, from: PresentationStore.alice, content: edit, at: 1_700_000_200_000),
        ])
        let frames = TestFrames()

        // Act
        let model = TimelineModel(context: store.timelineContext(frames: frames), room: Self.group, thread: .main)
        await frames.run { model.statistics.applications == 1 }
        let message = Self.messages(of: model)[try EventId("$text")]

        // Assert
        #expect(message?.style == .text)
        #expect(message?.document == RichContent.document(plainBody: "hello"))
        #expect(Self.messages(of: model)[try EventId("$edit")] == nil)
        await store.release()
    }

    /// An open timeline of an untagged room hides its server notice; tagging the room `m.server_notice` shows it
    /// with the server-notice style without reopening the timeline.
    @Test func taggingAnOpenRoomShowsItsServerNotice() async throws {
        // Arrange
        let store = try await Self.prepared()
        try await store.sync([TestMessage("$later", in: Self.group, from: PresentationStore.alice, content: Self.notice, at: 1_700_000_100_000)])
        let frames = TestFrames()
        let model = TimelineModel(context: store.timelineContext(frames: frames), room: Self.group, thread: .main)
        await frames.run { model.statistics.applications == 1 }
        let before = Self.styles(of: model)

        // Act
        try await Self.tag(Self.group, in: store)
        await frames.run { model.statistics.applications == 2 }
        let after = Self.styles(of: model)

        // Assert
        #expect(before.isEmpty)
        #expect(after == [try EventId("$later"): .serverNotice])
        await store.release()
    }

    /// A store with both rooms (the user and Alice joined) and the notices room tagged `m.server_notice`.
    static func prepared() async throws -> PresentationStore {
        let store = try await PresentationStore.make()
        try await store.join(Self.notices, name: "Server Notices", members: [PresentationStore.alice])
        try await store.join(Self.group, name: "Group", members: [PresentationStore.alice])
        try await tag(Self.notices, in: store)
        return store
    }

    /// Tags `room` `m.server_notice` as DC's room account-data writer does, marking `accountData` at the room.
    static func tag(_ room: RoomId, in store: PresentationStore) async throws {
        try await store.write { txn throws(StoreFailure) in
            let nid = try txn.intern(room)
            try txn.execute(
                TimelineTagWrite.room, Parameters(nid.value, Array(#"{"tags":{"m.server_notice":{}}}"#.utf8)),
                effect: .changes([.accountData: [.room(room)]]))
        }
    }

    /// The message rows of `model` by event.
    static func messages(of model: TimelineModel) -> [EventId: MessageItem] {
        var found: [EventId: MessageItem] = [:]
        for row in model.rows {
            guard case .item(.event(let event)) = row.id, case .message(let message) = row.content else {
                continue
            }
            found[event] = message
        }
        return found
    }

    /// The styles of the message rows of `model` by event.
    static func styles(of model: TimelineModel) -> [EventId: MessageStyle] {
        messages(of: model).mapValues(\.style)
    }
}

/// Writes a room's `m.tag` document (`updated_commit` is the pending commit, as DC's writer stamps it).
enum TimelineTagWrite: StoreStatement {
    /// The room's document.
    case room

    /// The room and the content bytes.
    typealias Bindings = Parameters<Int64, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT OR REPLACE INTO account_data (scope, room_nid, type, content, decode, updated_commit)
        VALUES (2, ?1, 'm.tag', ?2, 1, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
