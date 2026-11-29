import AppKit
import FabricAppRole
import FabricComponents
import FabricCore
import FabricE2EE
import FabricNotify
@testable import FabricPresentation
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricUI
import Foundation
import Synchronization
import Testing

/// The Mentions list's end line over the window's own store (DESIGN.md 3.5.6): a list with no mentions recorded on this
/// Mac never shows "No Mentions" while the server may still hold older ones; it says they are loading until the server
/// answers, and "No Mentions" comes only once the server has nothing older. A failed request says so and waits for Try
/// Again, which asks again. A server without the list leaves the list as it was before it could load older mentions.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MentionsEndLineTests {
    /// The server's answer held back: the list is the end line alone, saying older mentions are loading; once the
    /// server has none, "No Mentions" shows.
    @Test func anEmptyListLooksFinalOnlyOnceTheServerHasNothingOlder() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        let server = HeldOlderMentions()
        let (list, host) = Self.host(over: open, asking: server)
        await open.scene.settle { server.asked == 1 && list.older == .loading }

        // Act
        let waiting = (empty: list.showsEmptyState, rows: list.table.numberOfRows, line: list.endLine)
        server.answer(.stored(OlderMentionsPage(reported: 0, added: 0, next: .end)))
        await open.scene.settle { list.older == .none }
        let ended = (empty: list.showsEmptyState, line: list.endLine, asked: server.asked)
        server.answerAll(.stored(OlderMentionsPage(reported: 0, added: 0, next: .end)))
        host.close()
        await open.close()

        // Assert
        #expect(waiting.empty == false && waiting.rows == 1 && waiting.line == "Loading older mentions…", "\(waiting)")
        #expect(ended.empty && ended.line == "No older mentions." && ended.asked == 1, "\(ended)")
    }

    /// C-6 C-261: before the first local read has answered, the list shows no end row (the 52 pt line about older
    /// mentions on the server, which can ask for nothing yet). The forms look broke the fix by one line (the end line given
    /// before that read ends) and every Mentions test still passed.
    @Test func noEndRowShowsBeforeTheFirstLocalReadAnswers() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let server = HeldOlderMentions()

        // Act
        let (list, host) = Self.host(over: open, asking: server)
        list.table.reloadData()
        let line = list.endLine
        let rows = list.table.numberOfRows
        await open.scene.settle { server.asked == 1 }
        server.answer(.failed(.unsupported))
        await open.scene.settle { list.showsEmptyState }
        host.close()
        await open.close()

        // Assert
        #expect(line == nil, "the end line before the first read: \(line ?? "")")
        #expect(rows == 0)
    }

    /// C-6 C-261: a first local read that fails shows its local retry and no end row: the server's older mentions cannot
    /// be asked for before the store has been read.
    @Test func aFailedFirstLocalReadShowsNoEndRow() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let server = HeldOlderMentions()
        let reader = MentionsReadGate(open.session.surface.readers)
        await reader.setFailing(true)
        let (list, host) = Self.host(over: open, asking: server, reader: reader)

        // Act
        await open.scene.settle { list.localReadRetry != nil }
        list.table.reloadData()
        let line = list.endLine
        let rows = list.table.numberOfRows
        let shown = list.displayed.count
        await reader.setFailing(false)
        list.localReadRetry?.performClick(nil)
        await open.scene.settle { list.localReadRetry == nil && server.asked == 1 }
        server.answer(.failed(.unsupported))
        await open.scene.settle { list.showsEmptyState }
        host.close()
        await open.close()

        // Assert
        #expect(line == nil, "the end line after the failed read: \(line ?? "")")
        #expect(rows == shown)
    }

    /// A first local read refusal offers a local retry before any older-history request can begin.
    @Test func initiallyUnreadableMentionsRetryTheStoreBeforeTheServer() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let server = HeldOlderMentions()
        let reader = MentionsReadGate(open.session.surface.readers)
        await reader.setFailing(true)
        let (list, host) = Self.host(over: open, asking: server, reader: reader)
        await open.scene.settle { list.localReadRetry != nil }

        // Act
        let refused = await reader.reads
        let attemptsBefore = server.asked
        let button = try #require(list.localReadRetry)
        await reader.setFailing(false)
        button.performClick(nil)
        await open.scene.settle { list.localReadRetry == nil && server.asked == 1 }
        let attemptsAfter = await reader.reads
        server.answer(.failed(.unsupported))
        await open.scene.settle { list.showsEmptyState }
        host.close()
        await open.close()

        // Assert
        #expect(attemptsBefore == 0)
        #expect(attemptsAfter > refused)
        #expect(list.showsEmptyState)
    }

    /// The first read refused with nothing listed: the failure stands in the rows' place as the end line's cell, its
    /// sentence centred and Try Again under it drawn as a link, as a failed page of older mentions is, and that Try Again
    /// is the local retry. Fails if the first failure is drawn as the notice under the heading with a bordered button
    /// (two looks for the one list's retries, the Mentions renders of 2026-11-29).
    @Test func aFirstReadFailureReadsAsTheEndLinesFailure() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let server = HeldOlderMentions()
        let reader = MentionsReadGate(open.session.surface.readers)
        await reader.setFailing(true)

        // Act
        let (list, host) = Self.host(over: open, asking: server, reader: reader)
        await open.scene.settle { list.localReadRetry != nil }
        let cell = list.initialFailure
        let sameRetry = cell.map { $0.retry === list.localReadRetry } ?? false
        let words = cell?.line.stringValue
        let alignment = cell?.line.alignment
        let bordered = cell?.retry.isBordered
        let title = cell?.retry.title
        server.answerAll(.failed(.unsupported))
        host.close()
        await open.close()

        // Assert
        #expect(words == "Mentions couldn't be read on this Mac.")
        #expect(sameRetry)
        #expect(alignment == .center && bordered == false && title == "Try Again", "\(String(describing: alignment)) \(String(describing: bordered)) \(String(describing: title))")
    }

    /// Refresh failure retains the selected mention and Retry reads the local store, not older server pages.
    @Test func aLocalRefreshFailureKeepsTheSelectedMentionUsable() async throws {
        // Arrange
        let room = try RoomId("!room0:fabric.test")
        let event = try EventId("$reference:fabric.test")
        let open = try await OpenWindow.launch(rooms: 1, extra: [SceneMessage.text(event.rawValue, in: room, body: "Reading notes", at: 1_700_000_100_000)]) { scene, account in
            try await scene.writeAsOwner(of: account.key, projections: true) { transaction throws(StoreFailure) in
                _ = try ServerHighlights.record(event, room: room, threadRoot: nil, in: &transaction)
            }
        }
        let server = HeldOlderMentions()
        let reader = MentionsReadGate(open.session.surface.readers)
        let feed = ChangeFeed()
        let (list, host) = Self.host(over: open, asking: server, reader: reader, feed: feed)
        await open.scene.settle { list.displayed.map(\.id) == [event] && server.asked == 1 }
        server.answer(.notOwned)
        await open.scene.settle { list.older.isFailed && list.endCell?.retry.isHidden == false }
        list.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)

        // Act
        await reader.setFailing(true)
        feed.publish(CommitRecord(commitSeq: try CommitSeq(900), generation: try FabricCore.OwnershipGeneration(1), origin: .otherProcess, changes: .everything))
        await open.scene.settle { list.localReadRetry != nil }
        let retained = (list.displayed.map(\.id), list.table.selectedRow)
        let serverRetryWhileUnreadable = list.endCell?.retry.isHidden == false
        let refused = await reader.reads
        let retry = try #require(list.localReadRetry)
        await reader.setFailing(false)
        retry.performClick(nil)
        await open.scene.settle { list.localReadRetry == nil && list.endCell?.retry.isHidden == false }
        let after = await reader.reads
        let asked = server.asked
        host.close()
        await open.close()

        // Assert
        #expect(retained.0 == [event] && retained.1 == 0)
        #expect(after > refused && asked == 1)
        #expect(!serverRetryWhileUnreadable)
    }

    /// A failed request shows its line and Try Again, and asks nothing more by itself; pressing Try Again asks again.
    @Test func aFailedRequestWaitsForTryAgain() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        let server = HeldOlderMentions()
        let (list, host) = Self.host(over: open, asking: server)
        await open.scene.settle { server.asked == 1 }
        server.answer(.notOwned)
        await open.scene.settle { list.older.isFailed && list.endCell?.retry.isHidden == false }

        // Act
        let failed = (asked: server.asked, line: list.endCell?.line.stringValue, empty: list.showsEmptyState)
        list.endCell?.retry.performClick(nil)
        await open.scene.settle { server.asked == 2 }
        let retried = server.asked
        server.answer(.stored(OlderMentionsPage(reported: 0, added: 0, next: .end)))
        await open.scene.settle { list.older == .none }
        server.answerAll(.notOwned)
        host.close()
        await open.close()

        // Assert
        #expect(failed.asked == 1 && failed.line == "Older mentions couldn't be loaded from the server." && !failed.empty)
        #expect(retried == 2)
    }

    /// A server without the notifications list: the list ends where it ended before it could load older mentions,
    /// "No Mentions" with no end line, and nothing more is asked or said.
    @Test func aServerWithoutTheListEndsTheListAsBefore() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        let server = HeldOlderMentions()
        let (list, host) = Self.host(over: open, asking: server)
        await open.scene.settle { server.asked == 1 }

        // Act
        server.answer(.failed(.unsupported))
        await open.scene.settle { list.older == .unsupported }
        list.view.layoutSubtreeIfNeeded()
        await open.scene.settle { true }
        let ended = (empty: list.showsEmptyState, rows: list.table.numberOfRows, line: list.endLine, cell: list.endCell, asked: server.asked)
        server.answerAll(.notOwned)
        host.close()
        await open.close()

        // Assert
        #expect(ended.empty)
        #expect(ended.rows == 0)
        #expect(ended.line == nil && ended.cell == nil)
        #expect(ended.asked == 1)
    }

    /// Once the server has nothing older, or keeps no list, the end line says whether encrypted history is still to be
    /// read here: an encrypted conversation whose older messages are not loaded, or one holding a message not decrypted,
    /// says older encrypted messages are checked once this Mac can read them, in place of "No older mentions." or of no
    /// line, and "No Mentions" does not show; a conversation in the clear with older messages not loaded changes nothing,
    /// since the server lists its mentions.
    @Test(arguments: UnreadHistory.allCases, [OlderMentionsResult.stored(OlderMentionsPage(reported: 0, added: 0, next: .end)), .failed(.unsupported)])
    func theEndSaysWhenEncryptedHistoryIsStillToBeRead(_ history: UnreadHistory, _ answer: OlderMentionsResult) async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, state: history.state) { scene, account in
            try await history.store(in: scene, account: account.key)
        }
        let server = HeldOlderMentions()
        let (list, host) = Self.host(over: open, asking: server)
        await open.scene.settle { server.asked == 1 }

        // Act
        server.answer(answer)
        await open.scene.settle { list.older == .none || list.older == .unsupported }
        list.view.layoutSubtreeIfNeeded()
        await open.scene.settle { true }
        let ended = (empty: list.showsEmptyState, line: list.endLine, shown: list.endCell?.line.stringValue)
        server.answerAll(.notOwned)
        host.close()
        await open.close()

        // Assert
        let finalLine: String? = if case .stored = answer { "No older mentions." } else { nil }
        switch history {
        case .encryptedNotLoaded, .encryptedNotDecrypted:
            #expect(ended.line == "Older encrypted messages are checked for mentions once this Mac can read them.")
            #expect(ended.shown == ended.line)
            #expect(!ended.empty)
        case .clearNotLoaded:
            #expect(ended.line == finalLine)
            #expect(ended.empty)
        }
    }

    /// A mention this Mac cannot decrypt reads as its row in the conversation reads (DESIGN 3.8.3): "Unable to decrypt · "
    /// and the short reason, whatever remedies the window gives; the full sentence is only behind the row's Why?.
    @Test func anUnreadableMentionSaysWhatItsTimelineRowSays() throws {
        // Arrange
        let list = MentionsListViewController(scheduler: NoMentionFrames(), locale: Locale(identifier: "en_US")) { _ in }
        let event = try EventId("$sealed:example.org")
        let room = try RoomId("!secret:example.org")
        let header = EventHeader(
            event: event, sender: try UserId("@bob:example.org"), senderLabel: .named(UserText("Bob")), authorship: .others,
            timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "09:00", edit: .unedited, reactions: [], thread: .none,
            authenticity: .notEncrypted)
        let row = MentionRow(
            id: event, room: room, roomName: nil, time: "09:00", event: .shown(.undecryptable(header, .sentBeforeThisDevice)),
            destination: .event(try AccountKey("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"), room, event, .main))
        let remedies = UndecryptableRemedies(thisMac: .unverified, keyStorage: true)

        // Act
        list.undecryptableRemedies = remedies
        let words = list.words(of: row)

        // Assert
        #expect(words.excerpt == UndecryptableText.line(of: .sentBeforeThisDevice))
        #expect(words.excerpt == "Unable to decrypt · Sent before this Mac")
        #expect(words.sender == "Bob")
    }

    /// A Mentions list of the window's account asking `server`, in a window of its own that is never ordered on screen.
    static func host(over open: OpenWindow, asking server: HeldOlderMentions, reader: (any SnapshotReading)? = nil, feed: ChangeFeed? = nil) -> (MentionsListViewController, NSWindow) {
        let surface = open.session.surface
        let list = MentionsListViewController(scheduler: open.window.scheduler, locale: Locale(identifier: "en_US")) { _ in }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentViewController = list
        window.setContentSize(NSSize(width: 320, height: 600))
        window.layoutIfNeeded()
        list.view.layoutSubtreeIfNeeded()
        list.show(
            MentionsListModel(
                own: OwnDevice(user: open.account.userId, device: open.account.deviceId, account: open.account.key), rooms: .every,
                reader: reader ?? surface.readers, feed: feed ?? surface.feed, scheduler: open.window.scheduler,
                formatter: TimeFormatter(calendar: Calendar(identifier: .gregorian), locale: Locale(identifier: "en_US")), older: server))
        return (list, window)
    }
}

/// Allows a Mentions test to refuse local reads until it has checked the notice.
private actor MentionsReadGate: SnapshotReading {
    /// The real store behind the failure switch.
    private let reader: any SnapshotReading
    /// Whether the next read may run.
    private var failing = false
    /// Counts every attempted local read.
    private(set) var reads = 0

    /// Creates a gate over the production reader.
    init(_ reader: any SnapshotReading) { self.reader = reader }

    /// Controls the fault until the test explicitly allows retry.
    func setFailing(_ state: Bool) { failing = state }

    /// Runs the real query once the store is available again.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws(StoreFailure) -> Versioned<Value> {
        reads += 1
        if failing { throw .busy }
        return try await reader.read(body)
    }
}

/// History the window's one conversation holds that the list's end may speak of.
enum UnreadHistory: CaseIterable, Sendable, CustomTestStringConvertible {
    /// An encrypted conversation whose older messages are not loaded: its first sync was limited.
    case encryptedNotLoaded
    /// An encrypted conversation, loaded, that holds a message whose key this Mac never received.
    case encryptedNotDecrypted
    /// A conversation in the clear whose older messages are not loaded.
    case clearNotLoaded

    /// The conversation's state: encryption for the encrypted ones.
    var state: [Int: [SceneState]] {
        switch self {
        case .encryptedNotLoaded, .encryptedNotDecrypted: [0: [SceneState(type: "m.room.encryption", content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#)]]
        case .clearNotLoaded: [:]
        }
    }

    /// The messages its sync places.
    var messages: [SceneMessage] {
        let room = try! RoomId("!room0:fabric.test")
        return switch self {
        case .encryptedNotDecrypted: [SceneMessage.encrypted("$sealed:fabric.test", in: room, at: 1_700_000_100_000)]
        case .encryptedNotLoaded, .clearNotLoaded: [SceneMessage.text("$m:fabric.test", in: room, body: "hello", at: 1_700_000_100_000)]
        }
    }

    /// How its sync meets older history.
    var gap: SceneSyncHistory {
        switch self {
        case .encryptedNotLoaded, .clearNotLoaded: .gapAbove("p_older")
        case .encryptedNotDecrypted: .continuous
        }
    }

    /// The name in the test's arguments.
    var testDescription: String {
        "\(self)"
    }

    /// Places the messages, and for a message not decrypted records it as the sync's decryption step records one whose key
    /// this Mac never received (the scene places messages without that step).
    func store(in scene: AppScene, account: AccountKey) async throws {
        try await scene.sync(messages, in: account, history: gap)
        guard case .encryptedNotDecrypted = self, let sealed = messages.first else {
            return
        }
        let event = try EventId(sealed.id)
        try await scene.writeAsOwner(of: account, projections: true) { txn throws(StoreFailure) in
            try txn.execute(TestUndecryptableWrite.insert, event.rawValue, effect: .changes([.decryption: [.event(sealed.room, event)]]))
        }
    }
}

/// Records a stored message as undecryptable, its key never received (EI's `undecryptable` row, reason "sent before this
/// device").
enum TestUndecryptableWrite: StoreStatement {
    /// By event ID.
    case insert

    /// The event ID.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO undecryptable (event_nid, room_nid, session_id, sender_nid, reason, reason_detail, priority, first_seq)
        SELECT e.event_nid, e.room_nid, 'session-never-shared', e.sender_nid, 2, NULL, 4, 1
        FROM event_ref AS r JOIN event AS e ON e.event_nid = r.event_nid WHERE r.event_id = ?1
        """
    }
    /// EI's.
    var module: SchemaModuleID { SchemaModuleID("e2ee") }
}

/// A server whose answers the test gives one at a time: each request waits until `answer(_:)`.
final class HeldOlderMentions: OlderMentionsRequesting {
    /// The requests made, the parked requests, and whether the test finished.
    private let state = Mutex<(asked: Int, waiting: [TrackedResumer<OlderMentionsResult, Never>], finished: Bool)>((0, [], false))

    /// The requests made so far.
    var asked: Int {
        state.withLock { $0.asked }
    }

    /// Answers the oldest waiting request with `result`.
    func answer(_ result: OlderMentionsResult) {
        let waiter = state.withLock { $0.waiting.isEmpty ? nil : $0.waiting.removeFirst() }
        waiter?.resume(returning: result)
    }

    /// Answers every request still waiting with `result`, so none outlives the test.
    func answerAll(_ result: OlderMentionsResult) {
        let waiters = state.withLock { state in
            state.finished = true
            defer { state.waiting.removeAll() }
            return state.waiting
        }
        waiters.forEach { $0.resume(returning: result) }
    }

    /// Waits for the test's answer.
    func olderMentions(from token: String?) async -> OlderMentionsResult {
        await TrackedContinuation.wait { (resumer: TrackedResumer<OlderMentionsResult, Never>) in
            let finished = state.withLock { state in
                state.asked += 1
                if !state.finished { state.waiting.append(resumer) }
                return state.finished
            }
            if finished { _ = resumer.resume(returning: .notOwned) }
        }
    }
}

/// A scheduler that never runs a frame: the test reads the list's words, which need none.
private final class NoMentionFrames: FrameScheduling {
    /// Never runs the client.
    func requestFrame(for client: any FrameClient) {}
}
