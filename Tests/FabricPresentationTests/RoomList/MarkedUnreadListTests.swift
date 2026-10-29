import FabricCore
import FabricE2EE
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// A room the user marked unread in the room list (`read_markers.md`, "Unread markers": "When the `unread` field is
/// `true`, clients SHOULD visually annotate the room to indicate that it is unread", in a treatment like that of rooms
/// with unread notifications; ES 1.8.4, DC 10.6): the flag arrives as `m.marked_unread` room account data through the
/// room ingest, the row carries the marked badge below every count, and the Unread filter lists the room.
@MainActor
@Suite(.scratchDirectory, .timeLimit(.minutes(1)))
struct MarkedUnreadListTests {
    /// The room of the badge table.
    static let room = try! RoomId("!marked:example.org")

    /// What a room holds besides the flag, and the badge it reads with the flag set and after the flag is cleared.
    enum Unread: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// Nothing unread.
        case nothing
        /// A notice, which counts but does not notify (`.m.rule.suppress_notices`).
        case quiet
        /// A message, which notifies.
        case notifying
        /// A message mentioning the account, which highlights.
        case highlight

        /// The case's name.
        var testDescription: String { rawValue }

        /// The message placed, when any.
        func message(in room: RoomId) -> TestMessage? {
            switch self {
            case .nothing: nil
            case .quiet: TestMessage("$quiet", in: room, from: PresentationStore.alice, content: #"{"msgtype":"m.notice","body":"bot"}"#, at: 1_700_000_100_000)
            case .notifying: TestMessage("$plain", in: room, body: "hello")
            case .highlight:
                TestMessage(
                    "$mention", in: room, from: PresentationStore.alice,
                    content: #"{"msgtype":"m.text","body":"look here","m.mentions":{"user_ids":["@me:example.org"]}}"#, at: 1_700_000_100_000)
            }
        }

        /// The badge with the flag set: the counts take precedence over the mark.
        var marked: RoomBadge {
            switch self {
            case .nothing: .markedUnread
            case .quiet: .quiet
            case .notifying: .notify(.exact(1))
            case .highlight: .highlight(.exact(1))
            }
        }

        /// The badge once the flag is cleared.
        var cleared: RoomBadge {
            switch self {
            case .nothing: .none
            case .quiet, .notifying, .highlight: marked
            }
        }
    }

    /// The rows of `store`'s list under `filter`, as a list model's first application reads them.
    static func rows(of store: PresentationStore, filter: RoomListFilter = .all) async -> [RoomListItem] {
        let frames = TestFrames()
        let model = RoomListModel(
            own: PresentationStore.own, reader: store.readers, feed: store.feed, scheduler: frames, freshness: FreshnessBoard(),
            locale: Locale(identifier: "en_US_POSIX"))
        model.setFilter(filter)
        await frames.run {
            let statistics = model.statistics
            return statistics.applications >= 1 && statistics.applications + statistics.discardedResults == statistics.readsStarted
        }
        return model.content.items
    }

    /// The badge of a room with the flag synced true, and again after a sync of false: a room with nothing unread
    /// reads `markedUnread` and then nothing; a quiet, notifying or highlighting count outranks the mark either way.
    @Test(arguments: Unread.allCases)
    func markedUnreadRoomCarriesTheMarkedBadge(_ unread: Unread) async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Marked", members: [PresentationStore.alice])
        if let message = unread.message(in: Self.room) {
            try await store.sync([message])
        }

        // Act
        try await store.syncRoomAccountData(Self.room, type: "m.marked_unread", content: #"{"unread":true}"#)
        let marked = await Self.rows(of: store).first { $0.id == Self.room }?.badge
        try await store.syncRoomAccountData(Self.room, type: "m.marked_unread", content: #"{"unread":false}"#)
        let cleared = await Self.rows(of: store).first { $0.id == Self.room }?.badge
        await store.release()

        // Assert
        #expect(marked == unread.marked)
        #expect(cleared == unread.cleared)
    }

    /// Of a marked-only room, a room with nothing unread and a room with an unread message, the Unread filter lists
    /// exactly the marked and the unread room; once the flag is cleared it lists the unread room alone.
    @Test func unreadFilterIncludesAMarkedOnlyRoom() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let marked = try RoomId("!flagged:example.org")
        let quiet = try RoomId("!read:example.org")
        let busy = try RoomId("!busy:example.org")
        try await store.join(marked, name: "Flagged", members: [PresentationStore.alice])
        try await store.join(quiet, name: "Read", members: [PresentationStore.alice])
        try await store.join(busy, name: "Busy", members: [PresentationStore.alice])
        try await store.sync([TestMessage("$news", in: busy, body: "news")])
        try await store.syncRoomAccountData(marked, type: "m.marked_unread", content: #"{"unread":true}"#)

        // Act
        let listed = await Self.rows(of: store, filter: .unread).map(\.id)
        try await store.syncRoomAccountData(marked, type: "m.marked_unread", content: #"{"unread":false}"#)
        let afterClearing = await Self.rows(of: store, filter: .unread).map(\.id)
        await store.release()

        // Assert
        #expect(Set(listed) == [marked, busy])
        #expect(afterClearing == [busy])
    }
}
