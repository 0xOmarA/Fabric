import AppKit
import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

@testable import FabricUI

/// One place for where a conversation's unread messages start (R10): the sidebar's count, the New line and the landing
/// of a conversation opened at its read position read the same answer (`UnreadStart`: the count's read position and the
/// first event after it that the count counts), never `m.fully_read`. For each of the inputs that once made them
/// disagree, the count is the expected number, the New line sits right above the expected first unread message (or is
/// absent when the count is zero), and the conversation opened at its read position shows that message.
@MainActor
@Suite(.scratchDirectory)
struct UnreadStartAgreesTests {
    /// The room.
    nonisolated static let room = try! RoomId("!start:example.org")

    @Test(arguments: StartCase.all)
    func theCountTheNewLineAndTheLandingAgreeOnWhereUnreadStarts(_ input: StartCase) async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Start", members: [ListsStore.alice])
        try await input.arrange(store)
        let window = TimelineWindow(store: store)

        // Act
        let counted = try await Self.mainCount(store)
        let start = try await Self.start(store)
        var expected: OrderKey?
        if let first = input.first {
            expected = try await Self.key(of: first, store)
        }
        let model = window.model(of: Self.room, anchor: .readPosition)
        window.timeline.show(model, history: window.pagination)
        await window.run { !window.timeline.displayed.isEmpty && model.backward == .idle && window.scheduler.state == .paused }
        let shown = window.timeline.displayed
        let line = shown.firstIndex { $0.content == .readMarker }
        let underLine = line.flatMap { index in shown[(index + 1)...].first { if case .daySeparator = $0.content { false } else { true } }?.id }
        let firstShown = input.first.map { window.timeline.showsTop(of: .item(.event(try! EventId($0)))) }
        window.close()
        await store.release()

        // Assert
        #expect(counted == input.count, "\(input): the count")
        #expect(start == expected, "\(input): where unread starts")
        #expect(underLine == input.first.map { .item(.event(try! EventId($0))) }, "\(input): the row under the New line")
        #expect(firstShown ?? true, "\(input): the first unread message is not on screen")
    }

    /// The main count the sidebar shows.
    static func mainCount(_ store: ListsStore) async throws -> Int {
        try await store.readers.read { snapshot throws(StoreFailure) in
            switch try UnreadRead.counts(of: Self.room, account: StartCase.me, in: snapshot) {
            case .counted(let counts): counts.main.unread.value
            case .notCounted: -1
            }
        }.value
    }

    /// Where unread starts, by its main-sequence key.
    static func start(_ store: ListsStore) async throws -> OrderKey? {
        try await store.readers.read { snapshot throws(StoreFailure) -> OrderKey? in
            guard case .interned(let nid) = try snapshot.lookup(Self.room) else {
                return nil
            }
            guard case .event(let key, _) = try UnreadStart.first(room: nid, roomId: Self.room, account: StartCase.me, in: snapshot) else {
                return nil
            }
            return key
        }.value
    }

    /// The main-sequence key of the event `id`.
    static func key(of id: String, _ store: ListsStore) async throws -> OrderKey? {
        let event = try EventId(id)
        return try await store.readers.read { snapshot throws(StoreFailure) -> OrderKey? in
            guard case .interned(let reference) = try snapshot.lookup(event) else {
                return nil
            }
            return try snapshot.query(EventKeyProbe.ofEvent, reference.nid).first
        }.value
    }
}

/// One input to where unread starts.
struct StartCase: Sendable, CustomStringConvertible {
    /// Its name.
    let name: String
    /// The messages and state, oldest first.
    let events: [ListsMessage]
    /// The own receipt's event, if any.
    let receipt: String?
    /// The `m.fully_read` marker's event, if any.
    let fullyRead: String?
    /// Whether the room is marked unread by hand.
    let markedUnread: Bool
    /// The count the sidebar shows.
    let count: Int
    /// The first unread event, if any.
    let first: String?

    /// Its name.
    var description: String { name }

    /// The other member who writes.
    static let alice = try! UserId("@alice:example.org")
    /// The account's own user.
    static let me = try! UserId("@me:example.org")

    /// Stores the case's events, receipt, marker and flag.
    func arrange(_ store: ListsStore) async throws {
        _ = try await store.sync(events)
        if let receipt {
            try await store.receipt(UnreadStartAgreesTests.room, from: StartCase.me, at: receipt)
        }
        if let fullyRead {
            try await store.syncRoomAccountData(UnreadStartAgreesTests.room, type: "m.fully_read", content: #"{"event_id":"\#(fullyRead)"}"#)
        }
        if markedUnread {
            try await store.syncRoomAccountData(UnreadStartAgreesTests.room, type: "m.marked_unread", content: #"{"unread":true}"#)
        }
    }

    /// A message from `sender` at second `index`.
    static func message(_ id: String, from sender: UserId = StartCase.alice, at index: Int, body: String = "words") -> ListsMessage {
        ListsMessage(id, in: UnreadStartAgreesTests.room, from: sender, body: body, at: 1_700_000_100_000 + Int64(index) * 1_000)
    }

    /// The cases: the inputs the review found, and the two ends.
    static let all: [StartCase] = {
        let room = UnreadStartAgreesTests.room
        let five = (1...5).map { message("$m\($0)", at: $0) }
        let root = message("$root", at: 1)
        let replies = (2...3).map { index in
            ListsMessage(
                "$t\(index)", in: room, from: StartCase.alice, type: "m.room.message",
                content: #"{"msgtype":"m.text","body":"in the thread","m.relates_to":{"rel_type":"m.thread","event_id":"$root"}}"#,
                at: 1_700_000_100_000 + Int64(index) * 1_000)
        }
        let joins = ["@bob:example.org", "@carol:example.org"].enumerated().map { index, user in
            ListsMessage("$join\(index)", in: room, from: try! UserId(user), type: "m.room.member", content: #"{"membership":"join"}"#,
                at: 1_700_000_102_000 + Int64(index) * 1_000, stateKey: user)
        }
        return [
            StartCase(name: "everything read", events: five, receipt: "$m5", fullyRead: nil, markedUnread: false, count: 0, first: nil),
            StartCase(name: "fully read behind the receipt", events: five, receipt: "$m3", fullyRead: "$m1", markedUnread: false, count: 2, first: "$m4"),
            StartCase(name: "fully read ahead of the receipt", events: five, receipt: "$m1", fullyRead: "$m5", markedUnread: false, count: 4, first: "$m2"),
            StartCase(
                name: "an own message after an older fully read",
                events: [message("$m1", at: 1), message("$m2", at: 2), message("$m3", from: StartCase.me, at: 3), message("$m4", at: 4)],
                receipt: nil, fullyRead: "$m1", markedUnread: false, count: 1, first: "$m4"),
            StartCase(name: "only thread replies unread", events: [root] + replies, receipt: "$root", fullyRead: nil, markedUnread: false, count: 0, first: nil),
            StartCase(
                name: "activity lines before the first unread message", events: [message("$m1", at: 1)] + joins + [message("$m2", at: 5)],
                receipt: "$m1", fullyRead: nil, markedUnread: false, count: 1, first: "$m2"),
            StartCase(name: "marked unread with nothing unread", events: five, receipt: "$m5", fullyRead: nil, markedUnread: true, count: 0, first: nil),
            // N28L-24, once ReadMarkerCapabilityTests' other-device case: with no receipt, the own message marks the position,
            // and another device's m.fully_read moved past the first unread message, synced after the messages, leaves the
            // line above that message, where the count puts it.
            StartCase(
                name: "fully read moved ahead by another device without a receipt",
                events: [message("$m1", from: StartCase.me, at: 1), message("$m2", at: 2), message("$m3", at: 3), message("$m4", at: 4)],
                receipt: nil, fullyRead: "$m3", markedUnread: false, count: 3, first: "$m2"),
        ]
    }()
}

/// The main-sequence key of a placed event.
enum EventKeyProbe: StoreQuery {
    /// By event.
    case ofEvent

    /// The event.
    typealias Bindings = EventNid
    /// Its key.
    typealias Row = OrderKey

    /// The SQL.
    var sql: StaticString {
        "SELECT order_key FROM timeline_item WHERE event_nid = ?1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// A test's probe.
    var heat: StatementHeat { .ordinary }
}
