import AppKit
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The owner's family of list faults made impossible to return (2026-11-16 and 17: the newest message drawn below the
/// end, a blank band, a list swapping between two sets of rows): every kind of update the transcript applies, far above
/// the screen (the list at its end), on screen, below the screen (the list scrolled to its middle), and in a conversation
/// shorter than its pane, each in the order that hurts: Alice and Bob take turns, so a changed row's neighbours stay as they were and nothing between it and the
/// screen is noted again. After each: the list never shows an update without its rows, settles without swapping, no row
/// view is off its row, the rows that were on screen keep their places unless the change is on screen, a conversation
/// shorter than its pane keeps resting on the edge it rested on (its top today, its bottom once it sits at the bottom as
/// Slack's does), and no guard of the transcript fires (the window's teardown fails a test in which one does). Newer
/// pages after a jump back in history (a search result, a link) hold the same.
///
/// The kinds the interface's test store gives; the echo that becomes its event, older pages from the server and a late
/// key are the app's own harnesses'. The New line does not move while the conversation shows (it stays where the person came in,
/// as Slack's does), so a read position moving on is no update of the list; the line going is.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct EveryUpdateKeepsRowsOnTheirRows {
    /// The conversation.
    static let room = try! RoomId("!rows:example.org")
    /// A long message: two lines in the window.
    static let long = "Sharing a few field notes from our launch research before the review, the strongest signal is keeping the first week simple and visible for everyone."
    /// The first message's time.
    static let start: Int64 = 1_700_000_000_000
    /// A day.
    static let day: Int64 = 86_400_000

    /// What changes.
    enum Kind: String, CaseIterable, Sendable {
        /// A message deleted: its row becomes the shorter removal line (replaced).
        case deleted
        /// A message edited to a longer text: the same row taller.
        case edited
        /// A reaction added: the row gains its pills.
        case reactionAdded
        /// A reaction taken back: the row loses its pills.
        case reactionRemoved
        /// Joins and leaves shown again: a folded line appears.
        case foldOpened
        /// Joins and leaves hidden: a folded line goes.
        case foldClosed
        /// The person reads to the end: the New line goes.
        case newLineGone
        /// A message on a new day arrives: a date line appears with it.
        case dateLineAppeared
        /// A day of joins only is hidden: its date line goes with its folded line.
        case dateLineGone
        /// A message arrives.
        case inserted
    }

    /// Where the change is, against the screen.
    enum Place: String, CaseIterable, Sendable {
        /// More than a screen above, the list at its end.
        case above
        /// On screen, the list at its end.
        case inside
        /// Below the screen, the list scrolled to its middle.
        case below
        /// In a conversation shorter than its pane, every row on screen.
        case short
    }

    /// One case of the table.
    struct Case: Sendable, CustomTestStringConvertible {
        let kind: Kind
        let place: Place
        var testDescription: String { "\(kind.rawValue) \(place.rawValue)" }
    }

    /// Every kind at every place it can happen: what arrives arrives at the end, so it is on screen or below it.
    nonisolated static let cases: [Case] = Kind.allCases.flatMap { kind in
        Place.allCases.compactMap { place in
            switch (kind, place) {
            case (.inserted, .above), (.dateLineAppeared, .above), (.newLineGone, .above): nil
            default: Case(kind: kind, place: place)
            }
        }
    }

    /// The message the change is about: far above the end, on screen at the end, below the middle, or the middle one
    /// of a short conversation.
    static func target(_ place: Place) -> Int {
        switch place {
        case .above: 8
        case .inside: 57
        case .below: 48
        case .short: 2
        }
    }

    /// How many messages the conversation of a case at `place` holds: sixty, or five in a short one.
    static func count(_ place: Place) -> Int {
        place == .short ? 5 : 60
    }

    /// Message `index`: every third long, a minute apart from `start`, moved on by `shift`.
    static func message(_ index: Int, shift: Int64 = 0) -> ListsMessage {
        ListsMessage("$m\(index)", in: room, from: sender(index), body: index.isMultiple(of: 3) ? "\(index): \(long)" : "message \(index)", at: start + shift + Int64(index) * 60_000)
    }

    /// Who sends message `index`: Alice and Bob in turn.
    static func sender(_ index: Int) -> UserId {
        index.isMultiple(of: 2) ? ListsStore.alice : ListsStore.bob
    }

    /// The conversation of a case: sixty messages (five in a short one) in turns, every third long, a minute apart; for the folding and
    /// date-line kinds, three people joining after the target (on a day of their own for the date line, which pushes the
    /// rest a day on); for a reaction taken back, Bob's reaction on the target.
    static func conversation(_ test: Case) throws -> [ListsMessage] {
        let target = Self.target(test.place)
        var events: [ListsMessage] = []
        var shift: Int64 = 0
        for index in 0..<count(test.place) {
            events.append(message(index, shift: shift))
            if index == target, [.foldOpened, .foldClosed, .dateLineGone].contains(test.kind) {
                if test.kind == .dateLineGone {
                    shift += day
                }
                for join in 0..<3 {
                    let user = "@joiner\(join):example.org"
                    events.append(
                        ListsMessage(
                            "$j\(join)", in: room, from: try UserId(user), type: "m.room.member", content: #"{"membership":"join","displayname":"Joiner \#(join)"}"#,
                            at: start + shift + Int64(index) * 60_000 + Int64(join + 1) * 1_000, stateKey: user))
                }
                if test.kind == .dateLineGone {
                    shift += day
                }
            }
        }
        if test.kind == .reactionRemoved {
            events.append(
                ListsMessage(
                    "$react", in: room, from: ListsStore.bob, type: "m.reaction", content: #"{"m.relates_to":{"rel_type":"m.annotation","event_id":"$m\#(target)","key":"👍"}}"#,
                    at: start + shift + 61 * 60_000))
        }
        return events
    }

    /// The change of `test`, as the store receives it.
    static func change(_ test: Case, store: ListsStore, model: TimelineModel) async throws {
        let target = Self.target(test.place)
        let later = start + 10 * day
        switch test.kind {
        case .deleted:
            try await store.sync([ListsMessage("$delete", in: room, from: sender(target), type: "m.room.redaction", content: #"{"redacts":"$m\#(target)"}"#, at: later)])
        case .edited:
            let body = "\(long) \(long)"
            try await store.sync([
                ListsMessage(
                    "$edit", in: room, from: sender(target), type: "m.room.message",
                    content: #"{"msgtype":"m.text","body":"* \#(body)","m.new_content":{"msgtype":"m.text","body":"\#(body)"},"m.relates_to":{"rel_type":"m.replace","event_id":"$m\#(target)"}}"#, at: later)
            ])
        case .reactionAdded:
            try await store.sync([
                ListsMessage("$react", in: room, from: ListsStore.bob, type: "m.reaction", content: #"{"m.relates_to":{"rel_type":"m.annotation","event_id":"$m\#(target)","key":"👍"}}"#, at: later)
            ])
        case .reactionRemoved:
            try await store.sync([ListsMessage("$unreact", in: room, from: ListsStore.bob, type: "m.room.redaction", content: #"{"redacts":"$react"}"#, at: later)])
        case .foldOpened:
            model.showActivity(.everything)
        case .foldClosed, .dateLineGone:
            model.showActivity(.joinsAndLeavesOff)
        case .newLineGone:
            try await store.receipt(room, from: ListsStore.me, at: "$m\(count(test.place) - 1)")
        case .dateLineAppeared:
            try await store.sync([ListsMessage("$nextday", in: room, from: ListsStore.alice, body: "the next day", at: later)])
        case .inserted:
            try await store.sync([ListsMessage("$arrived", in: room, from: ListsStore.alice, body: "one more", at: start + 61 * 60_000)])
        }
    }

    /// The loaded row views that are not on their row.
    static func misplaced(_ timeline: TimelineViewController) -> [String] {
        let table = timeline.table
        var found: [String] = []
        table.enumerateAvailableRowViews { view, row in
            let rect = table.rect(ofRow: row)
            if abs(view.frame.minY - rect.minY) > 0.5 || abs(view.frame.height - rect.height) > 0.5 {
                found.append("\(row): \(view.frame.minY) on \(rect.minY)")
            }
        }
        return found
    }

    /// Where the rows rest in the pane: the gap above the first row and below the last, in the pane's points, and whether
    /// they fit in it.
    struct Rest: Equatable {
        let above: CGFloat
        let below: CGFloat
        let fits: Bool

        /// The gap on the edge the rows rest on: the smaller one.
        var edge: (bottom: Bool, gap: CGFloat) {
            below < above ? (true, below) : (false, above)
        }
    }

    /// Where `timeline`'s rows rest in its pane.
    static func rest(_ timeline: TimelineViewController) -> Rest {
        let table = timeline.table
        let pane = timeline.scrollView.convert(timeline.scrollView.bounds, to: nil)
        guard table.numberOfRows > 0 else {
            return Rest(above: pane.height, below: pane.height, fits: true)
        }
        let first = table.convert(table.rect(ofRow: 0), to: nil)
        let last = table.convert(table.rect(ofRow: table.numberOfRows - 1), to: nil)
        let top = max(first.maxY, last.maxY)
        let bottom = min(first.minY, last.minY)
        return Rest(above: pane.maxY - top, below: bottom - pane.minY, fits: top - bottom < pane.height)
    }

    /// What one change did to the list.
    struct Outcome {
        /// Whether the rows shown changed.
        let changed: Bool
        /// How the list settled.
        let settling: TimelineSettling
        /// Frames and updates that showed no row at all.
        let emptyUpdates: Int
        /// Row views off their rows after it settled.
        let misplaced: [String]
        /// Rows on screen before that moved, at the same height.
        let moved: [String]
        /// Row views the table put back while it settled.
        let putBack: Int
        /// Where the rows rested before and after.
        let rest: (before: Rest, after: Rest)
    }

    /// Makes `change` (or follows one already asked for, such as a page a scroll asked for) and follows the list until it
    /// shows it and settles.
    static func observe(_ window: TimelineWindow, _ model: TimelineModel, change: () async throws -> Void) async rethrows -> Outcome {
        let timeline = window.timeline
        let shownBefore = timeline.displayed
        let placesBefore = window.visibleOffsets()
        let putBackBefore = timeline.table.rowViewsPutBack
        let restBefore = rest(timeline)
        var emptyFrames = 0
        try await change()
        await window.run {
            if timeline.table.numberOfRows == 0 {
                emptyFrames += 1
            }
            return timeline.displayed != shownBefore
        }
        let settling = await window.settle(model)
        let placesAfter = window.visibleOffsets(onScreenOnly: false)
        let moved = placesBefore.compactMap { row, place -> String? in
            guard let after = placesAfter[row], abs(after.height - place.height) < 0.5, abs(after.offset - place.offset) > 0.5 else {
                return nil
            }
            return "\(row) from \(place.offset) to \(after.offset)"
        }
        return Outcome(
            changed: timeline.displayed != shownBefore, settling: settling, emptyUpdates: emptyFrames + settling.updates.filter(\.rows.isEmpty).count,
            misplaced: misplaced(timeline), moved: moved, putBack: timeline.table.rowViewsPutBack - putBackBefore, rest: (restBefore, rest(timeline)))
    }

    /// The faults of `outcome` for a change at `place`: none when the list kept every row on its row.
    static func faults(_ outcome: Outcome, at place: Place) -> [String] {
        var faults: [String] = []
        if !outcome.changed {
            faults.append("the change never reached the list")
        }
        if !outcome.settling.settled || !outcome.settling.swaps.isEmpty {
            faults.append("the list did not settle: \(outcome.settling.swaps)")
        }
        if outcome.emptyUpdates > 0 {
            faults.append("the list showed an update without its rows")
        }
        if !outcome.misplaced.isEmpty {
            faults.append("row views off their rows: \(outcome.misplaced.prefix(4)) (\(outcome.putBack) put back)")
        }
        switch place {
        case .inside:
            break
        case .above, .below:
            if !outcome.moved.isEmpty || !outcome.settling.moves.isEmpty {
                faults.append("rows on screen moved: \(outcome.moved.prefix(3)) \(outcome.settling.moves)")
            }
        case .short:
            let (before, after) = outcome.rest
            if !before.fits || !after.fits {
                faults.append("the conversation is no longer shorter than its pane: \(before) \(after)")
            } else if before.edge.bottom != after.edge.bottom || abs(before.edge.gap - after.edge.gap) > 0.5 {
                faults.append("the rows left the edge they rested on: \(before) to \(after)")
            }
        }
        return faults
    }

    @Test(arguments: EveryUpdateKeepsRowsOnTheirRows.cases)
    func everyUpdateKeepsRowsOnTheirRows(_ test: Case) async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Rows", members: [ListsStore.alice, ListsStore.bob])
        try await store.sync(try Self.conversation(test))
        switch test.kind {
        case .newLineGone:
            try await store.receipt(Self.room, from: ListsStore.me, at: "$m\(Self.target(test.place))")
        default:
            break
        }
        let window = TimelineWindow(store: store)
        let model = window.model(of: Self.room)
        if test.kind == .foldOpened {
            model.showActivity(.joinsAndLeavesOff)
        }
        window.timeline.show(model, history: window.pagination)
        let timeline = window.timeline
        _ = await window.settle(model)
        if test.place == .below {
            let clip = timeline.scrollView.contentView
            clip.scroll(to: NSPoint(x: 0, y: timeline.table.rect(ofRow: 25).minY))
            timeline.scrollView.reflectScrolledClipView(clip)
            window.layout()
            _ = await window.settle(model)
        }

        // Act
        let outcome = try await Self.observe(window, model) { try await Self.change(test, store: store, model: model) }
        window.close()
        await store.release()

        // Assert
        #expect(Self.faults(outcome, at: test.place).isEmpty, "\(Self.faults(outcome, at: test.place))")
    }

    /// A jump back in history (a search result, a link) opens the window around a message a thousand messages back; the
    /// person then reads down to the newest, and each newer page arrives below the screen while the window lets go of
    /// rows above it. At every page the list keeps every row on its row and the rows on screen where they were.
    @Test func newerPagesAfterAJumpBackInHistoryKeepRowsOnTheirRows() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Rows", members: [ListsStore.alice, ListsStore.bob])
        let events = (0..<1_000).map { Self.message($0) }
        for first in stride(from: 0, to: events.count, by: 500) {
            try await store.sync(Array(events[first..<first + 500]))
        }
        let window = TimelineWindow(store: store)
        let model = window.model(of: Self.room, anchor: .around(try EventId("$m150")))
        window.timeline.show(model, history: window.pagination)
        let timeline = window.timeline
        let opened = await window.settle(model)
        let newestMessage = TimelineRowID.item(.event(try EventId("$m999")))
        var pages: [[String]] = []

        // Act
        for _ in 0..<20 where !model.reachesLiveEnd {
            let clip = timeline.scrollView.contentView
            clip.scroll(to: NSPoint(x: 0, y: timeline.table.bounds.height - clip.bounds.height))
            timeline.scrollView.reflectScrolledClipView(clip)
            window.layout()
            let outcome = await Self.observe(window, model) {}
            pages.append(Self.faults(outcome, at: .below))
        }
        let newest = timeline.displayed.contains { $0.id == newestMessage }
        let faulty = pages.enumerated().filter { !$0.element.isEmpty }
        window.close()
        await store.release()

        // Assert
        #expect(opened.problems.isEmpty, "\(opened.problems)")
        #expect(pages.count >= 3)
        #expect(newest)
        #expect(faulty.isEmpty, "pages that moved rows: \(faulty.prefix(3))")
    }
}
