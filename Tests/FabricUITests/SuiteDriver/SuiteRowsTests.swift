import AppKit
import FabricCore
@testable import FabricPlatform
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The in-app driver's reads of drawn rows (`rows`, `rows-record`), which the real-app row B30 reads at every frame of a
/// send: each timeline message reads its row view's identity, configure count, label, cell kind and whether its text
/// is drawn; the identity stays while the view does; a recording reads them at every tick and stops by itself at its
/// limit, so a recording a row never stopped does not outlive that limit.
///
/// The driver reads every window of the process, as it does in the app, and other suites of this target show their own
/// windows at the same time (two of them show messages that read "short N"); so each test reads its rows by words only
/// its own messages hold (`tag`), and its table's placement in its own window.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SuiteRowsTests {
    /// The room.
    static let room = try! RoomId("!rows:example.org")

    /// Alice's message `body` at `second` seconds past the base time.
    static func message(_ id: String, _ body: String, at second: Int64) -> ListsMessage {
        ListsMessage(id, in: room, from: ListsStore.alice, type: "m.room.message", content: #"{"msgtype":"m.text","body":"\#(body)"}"#,
                     at: 1_700_000_100_000 + second * 1_000)
    }

    /// The driver's answer to `argv` in this process.
    static func answer(_ argv: [String]) -> SuiteDriverCommands.Answer {
        SuiteDriverCommands.answer(argv, pid: ProcessInfo.processInfo.processIdentifier) { NSApplication.shared }.answer
    }

    /// The JSON lines of `out` whose label holds `words`.
    static func lines(_ out: String, holding words: String) -> [[String: Any]] {
        out.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
            .filter { ($0["label"] as? String)?.contains(words) == true }
    }

    /// Words no other suite's message holds, which each of this suite's messages holds.
    static let tag = "rows-\(UUID().uuidString.prefix(8).lowercased())"

    /// A window over eight messages of Alice's, each holding `tag`.
    static func window(_ store: ListsStore) async throws -> TimelineWindow {
        try await store.join(room, name: "Rows", members: [ListsStore.alice])
        try await store.sync((0..<8).map { message("$m\($0)", "\(tag) short \($0)", at: Int64($0)) })
        let window = TimelineWindow(store: store)
        let model = await window.show(room)
        await window.run { model.backward == .idle && window.scheduler.state == .paused }
        window.layout()
        return window
    }

    /// `rows` lists the conversation's messages with their views' identities, configure counts, kinds and text; a
    /// recording's ticks list them too; the identities read the same while the table keeps the views (a message arriving
    /// later keeps them); `stop` without a recording and an unknown argument are refused. Whether the configure counts
    /// stay is the app's behaviour, which row B30 judges, not the driver's: on develop before the fix of the list's
    /// redraw on send, a message arriving configures every row on screen again (0 of 8 kept, 2026-11-17).
    ///
    /// Start and Stop run in one main-actor turn to check the sample taken before any timer tick. Suspending between
    /// them lets another suite use the driver's process-wide recorder. The later message still exercises the row
    /// view and configure counts across an actual timeline update.
    @Test func rowsReadEachMessagesViewAndTextAndARecordingReadsThemPerTick() async throws {
        // Arrange
        let pid = "\(ProcessInfo.processInfo.processIdentifier)"
        let store = try await ListsStore.make()
        let window = try await Self.window(store)

        // Act
        let before = Self.lines(Self.answer(["rows", pid]).out, holding: Self.tag)
        let started = Self.answer(["rows-record", pid, "start"])
        let stopped = Self.answer(["rows-record", pid, "stop"])
        let none = Self.answer(["rows-record", pid, "stop"])
        let unknown = Self.answer(["rows-record", pid, "again"])
        let recordingStopped = !SuiteRows.isRecording
        try await store.sync([Self.message("$later", "later one", at: 20)])
        let later = TimelineRowID.item(.event(try EventId("$later")))
        await window.run { window.timeline.displayed.contains { $0.id == later } && window.scheduler.state == .paused }
        window.layout()
        let after = Self.lines(Self.answer(["rows", pid]).out, holding: Self.tag)

        // Assert
        #expect(before.count >= 5, "read \(before.count) rows")
        #expect(before.allSatisfy { $0["room"] as? String == Self.room.rawValue && $0["thread"] == nil && $0["event"] is String })
        #expect(
            before.allSatisfy { ($0["text"] as? Bool) == true && ($0["kind"] as? String) == "timeline.message" },
            "read \(before.map { "\($0["kind"] ?? "no kind"), text \($0["text"] ?? "unread")" })")
        let views = Dictionary(before.map { (($0["label"] as? String) ?? "", ($0["view"] as? String) ?? "") }) { first, _ in first }
        let counts = Dictionary(before.map { (($0["label"] as? String) ?? "", ($0["configurations"] as? Int) ?? -1) }) { first, _ in first }
        let counted = after.filter { (($0["configurations"] as? Int) ?? -1) >= (counts[($0["label"] as? String) ?? ""] ?? Int.max) }
        let kept = after.filter { views[($0["label"] as? String) ?? ""] == ($0["view"] as? String) }
        #expect(kept.count == before.count, "kept \(kept.count) of \(before.count) views")
        #expect(before.allSatisfy { (($0["configurations"] as? Int) ?? 0) >= 1 }, "every row read a configure count")
        #expect(counted.count == before.count, "\(counted.count) of \(before.count) configure counts read and never fell")
        #expect(started.status == 0 && started.out == "recording\n", "Start returned \(started.status): \(started.err)")
        #expect(stopped.status == 0, "Stop returned \(stopped.status): \(stopped.err)")
        let lines = stopped.out.split(separator: "\n")
        let ticks = lines.compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        #expect(ticks.count == lines.count)
        let firstTick = try #require(ticks.first, "a successful Stop must return the snapshot taken by Start")
        #expect(firstTick["tick"] as? Int == 0)
        let rows = try #require(firstTick["rows"] as? [[String: Any]])
        #expect(rows.count { ($0["label"] as? String)?.contains(Self.tag) == true } == before.count)
        let tables = ticks.map { tick in
            ((tick["tables"] as? [[String: Any]]) ?? []).filter { ($0["window"] as? Int) == window.window.windowNumber }
        }
        #expect(ticks.allSatisfy { $0["tick"] is Int && $0["rows"] is [[String: Any]] })
        #expect(tables.allSatisfy { $0.contains { (($0["loaded"] as? Int) ?? 0) >= 5 } },
                "each tick reads the window's tables with their loaded rows: \(tables)")
        #expect(none.status == 3 && none.err == "no recording runs\n")
        #expect(unknown.status == 64)
        #expect(recordingStopped)
    }

    /// The same event can be drawn in the conversation and in its thread card. Each sample identifies its owning list.
    @Test func aRootReadsInItsConversationAndInItsThreadCard() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let conversation = try await Self.window(store)
        let root = try EventId("$m7")
        let item = try #require(conversation.timeline.displayed.first { $0.shownEvent == root })
        let thread = TimelineWindow(store: store, holding: .threadCard)
        let card = try #require(thread.card)
        let model = thread.model(of: Self.room, thread: .thread(root: root))
        let content = ThreadCardContent(room: Self.room, root: root, roomName: "Rows", kind: .channel, notEncrypted: true, repliesWords: "")

        // Act
        card.show(content, root: item, model: model, history: thread.pagination, composer: ComposerControllerFixture().controller)
        await thread.run { thread.timeline.displayed.contains { $0.shownEvent == root } && thread.scheduler.state == .paused }
        let conversationHost = try #require(conversation.window.contentView)
        let threadHost = try #require(thread.window.contentView)
        let mainRows = SuiteRows.rows(under: conversationHost, in: conversation.window)
        let threadRows = SuiteRows.rows(under: threadHost, in: thread.window)

        // Assert
        let main = try #require(mainRows.first { $0["event"] as? String == root.rawValue })
        let duplicate = try #require(threadRows.first { $0["event"] as? String == root.rawValue })
        #expect(main["room"] as? String == Self.room.rawValue)
        #expect(duplicate["room"] as? String == Self.room.rawValue)
        #expect(main["thread"] == nil)
        #expect(duplicate["thread"] as? String == root.rawValue)
    }

    /// A recording nobody stops ends by itself at its limit: its timer stops and its ticks stay at the limit. The start
    /// reads one tick; the test steps the recording tick by tick (`SuiteRows.tick`), never by the clock.
    @Test func aRecordingNobodyStopsEndsByItselfAtItsLimit() async throws {
        // Arrange
        let pid = "\(ProcessInfo.processInfo.processIdentifier)"
        let store = try await ListsStore.make()
        let window = try await Self.window(store)
        let limit = SuiteRows.limit
        SuiteRows.limit = 3
        defer { SuiteRows.limit = limit }

        // Act
        _ = Self.answer(["rows-record", pid, "start"])
        var running: [Bool] = []
        for _ in 0..<5 {
            SuiteRows.tick()
            running.append(SuiteRows.isRecording)
        }
        let stopped = Self.answer(["rows-record", pid, "stop"])
        _ = window

        // Assert
        #expect(running == [true, false, false, false, false], "running after each tick: \(running)")
        #expect(stopped.status == 0 && stopped.out.split(separator: "\n").count == 3)
    }

    /// A removed message's row reads, with frames in the window, the sentence it draws ("This message was deleted.") and
    /// the tile it draws it beside, so a real-app row can judge where one sits against the other (the owner's R16); a
    /// message's row reads its sender's name among its lines.
    @Test func rowsReadTheLinesAndMarksARowDrawsInTheWindow() async throws {
        // Arrange
        let pid = "\(ProcessInfo.processInfo.processIdentifier)"
        let store = try await ListsStore.make()
        let window = try await Self.window(store)
        let deleted = TimelineRowID.item(.event(try EventId("$m7")))
        try await store.sync([ListsMessage("$delete", in: Self.room, from: ListsStore.alice, type: "m.room.redaction", content: #"{"redacts":"$m7"}"#, at: 1_700_000_200_000)])
        await window.run {
            guard let row = window.timeline.displayed.first(where: { $0.id == deleted }), case .redacted = row.content else {
                return false
            }
            return window.scheduler.state == .paused
        }
        window.layout()

        // Act
        let lines = Self.answer(["rows", pid]).out.split(separator: "\n")
            .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
            .filter { $0["view"] != nil }

        // Assert
        let tombstone = lines.first { (($0["lines"] as? [[String: Any]]) ?? []).contains { ($0["text"] as? String) == "This message was deleted." } }
        let sentence = ((tombstone?["lines"] as? [[String: Any]]) ?? []).first { ($0["text"] as? String) == "This message was deleted." }
        let tile = ((tombstone?["marks"] as? [[String: Any]]) ?? []).first { ($0["shape"] as? String)?.hasPrefix("rounded") == true }
        let sentenceFrame = sentence?["frame"] as? [Double] ?? []
        let tileFrame = tile?["frame"] as? [Double] ?? []
        let rowFrame = tombstone?["frame"] as? [Double] ?? []
        #expect(sentenceFrame.count == 4 && tileFrame.count == 4, "the removed row's lines \(String(describing: tombstone?["lines"])) and marks \(String(describing: tombstone?["marks"]))")
        #expect(tileFrame.count == 4 && rowFrame.count == 4 && tileFrame[1] >= rowFrame[1] && tileFrame[1] + tileFrame[3] <= rowFrame[1] + rowFrame[3] + 0.5, "the tile \(tileFrame) lies in its row \(rowFrame), in the window")
        #expect(sentenceFrame.count == 4 && tileFrame.count == 4 && sentenceFrame[0] > tileFrame[0] + tileFrame[2], "the sentence \(sentenceFrame) is beside the tile \(tileFrame)")
        let named = lines.filter { ($0["label"] as? String)?.contains("\(Self.tag) short 0") == true }
        #expect(named.count == 1 && ((named.first?["lines"] as? [[String: Any]]) ?? []).isEmpty == false, "a message's row reads its lines: \(String(describing: named.first?["lines"]))")
    }

    /// A message with a reaction reads its text and its reactions as parts with frames in the window, the reactions under
    /// the text, so a real-app row can tell that reactions stay with their message at every frame of a resize (R12).
    @Test func rowsReadAMessagesTextAndReactionsAsParts() async throws {
        // Arrange
        let pid = "\(ProcessInfo.processInfo.processIdentifier)"
        let store = try await ListsStore.make()
        let window = try await Self.window(store)
        let reacted = TimelineRowID.item(.event(try EventId("$m6")))
        try await store.sync([ListsMessage(
            "$like", in: Self.room, from: ListsStore.alice, type: "m.reaction",
            content: #"{"m.relates_to":{"rel_type":"m.annotation","event_id":"$m6","key":"👍"}}"#, at: 1_700_000_300_000)])
        await window.run {
            guard let row = window.timeline.displayed.first(where: { $0.id == reacted }), let header = TimelineRowHeader.header(of: row.content) else {
                return false
            }
            return !header.reactions.isEmpty && window.scheduler.state == .paused
        }
        window.layout()

        // Act
        let lines = Self.lines(Self.answer(["rows", pid]).out, holding: "\(Self.tag) short 6")

        // Assert
        let parts = (lines.first?["parts"] as? [[String: Any]]) ?? []
        let text = parts.first { ($0["name"] as? String) == "text" }?["frame"] as? [Double] ?? []
        let reactions = parts.first { ($0["name"] as? String) == "reactions" }?["frame"] as? [Double] ?? []
        #expect(text.count == 4 && reactions.count == 4, "the reacted message's parts: \(parts)")
        #expect(text.count == 4 && reactions.count == 4 && reactions[1] + reactions[3] <= text[1] + 0.5,
                "the reactions \(reactions) sit under the text \(text), in the window (y up)")
    }

    /// `rows` ends with one placement line a table, which carries no label, so no reader takes one for a row; in the
    /// test's own window none of the transcript's loaded row views is off its row, and one moved 13 pt off its row reads
    /// as one off, by 13 pt.
    @Test func placementCountsRowViewsOffTheirRows() async throws {
        // Arrange
        let pid = "\(ProcessInfo.processInfo.processIdentifier)"
        let store = try await ListsStore.make()
        let window = try await Self.window(store)
        let transcript = { (lines: [[String: Any]]) -> [String: Any]? in
            lines.first { ($0["table"] as? String) == "TimelineTableView" }
        }
        let own = { transcript(SuiteRows.placements(in: [window.window])) }

        // Act
        let answered = Self.answer(["rows", pid]).out.split(separator: "\n")
            .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        let before = own()
        let table = window.timeline.table
        let moved = try #require((0..<table.numberOfRows).lazy.compactMap { table.rowView(atRow: $0, makeIfNecessary: false) }.first)
        moved.frame = moved.frame.offsetBy(dx: 0, dy: 13)
        let after = own()

        // Assert
        let line = transcript(answered)
        #expect(line != nil && line?["label"] == nil && line?["loaded"] is Int, "the answer's placement line: \(String(describing: line))")
        #expect((before?["loaded"] as? Int ?? 0) >= 5 && before?["off"] as? Int == 0, "before: \(String(describing: before))")
        #expect(after?["off"] as? Int == 1 && after?["largest"] as? Double == 13, "after: \(String(describing: after))")
    }

    /// A picture of rows laid over the list (the conversation pane's picture while the window switches conversations,
    /// row B41) reads as the rows it was taken of, in place of the rows drawn under it, as the screen shows them; once it
    /// is gone, the rows under it read again.
    @Test func aPictureOfRowsOverTheListReadsAsItsRows() async throws {
        // Arrange
        let pid = "\(ProcessInfo.processInfo.processIdentifier)"
        let store = try await ListsStore.make()
        let window = try await Self.window(store)
        let host = try #require(window.window.contentView)
        let taken = SuiteRows.rows(under: host, in: window.window).filter { ($0["label"] as? String)?.contains(Self.tag) == true }
        let picture = PictureOfRows(frame: host.bounds)
        picture.pictured = [["label": "\(Self.tag) pictured row", "kind": "timeline.message"]]

        // Act
        host.addSubview(picture, positioned: .above, relativeTo: nil)
        let covered = Self.lines(Self.answer(["rows", pid]).out, holding: Self.tag)
        picture.removeFromSuperview()
        let uncovered = Self.lines(Self.answer(["rows", pid]).out, holding: Self.tag)

        // Assert
        #expect(taken.count >= 5, "read \(taken.count) rows under the window's content")
        #expect(covered.map { $0["label"] as? String } == ["\(Self.tag) pictured row"], "\(covered.map { $0["label"] ?? "" })")
        #expect(uncovered.count == taken.count, "\(uncovered.count) rows after, \(taken.count) before")
    }
}

/// A picture of rows for `aPictureOfRowsOverTheListReadsAsItsRows`.
@MainActor
private final class PictureOfRows: NSView, SuiteRowsPicture {
    /// The rows it shows.
    var pictured: [[String: Any]] = []
}
