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
/// the screen (the list at its end), on screen, and below the screen (the list scrolled to its middle), each in the order
/// that hurts: Alice and Bob take turns, so a changed row's neighbours stay as they were and nothing between it and the
/// screen is noted again. After each: the list never shows an update without its rows, settles without swapping, no row
/// view is off its row, the rows that were on screen keep their places unless the change is on screen, and no guard of
/// the transcript fires (the window's teardown fails a test in which one does).
///
/// The kinds the interface's test store gives; the echo that becomes its event, history pages and a late key are the
/// app's own harnesses'. The New line does not move while the conversation shows (it stays where the person came in,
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

    /// The message the change is about: far above the end, on screen at the end, or below the middle.
    static func target(_ place: Place) -> Int {
        switch place {
        case .above: 8
        case .inside: 57
        case .below: 48
        }
    }

    /// Who sends message `index`: Alice and Bob in turn.
    static func sender(_ index: Int) -> UserId {
        index.isMultiple(of: 2) ? ListsStore.alice : ListsStore.bob
    }

    /// The conversation of a case: sixty messages in turns, every third long, a minute apart; for the folding and
    /// date-line kinds, three people joining after the target (on a day of their own for the date line, which pushes the
    /// rest a day on); for a reaction taken back, Bob's reaction on the target.
    static func conversation(_ test: Case) throws -> [ListsMessage] {
        let target = Self.target(test.place)
        var events: [ListsMessage] = []
        var shift: Int64 = 0
        for index in 0..<60 {
            events.append(
                ListsMessage("$m\(index)", in: room, from: sender(index), body: index.isMultiple(of: 3) ? "\(index): \(long)" : "message \(index)", at: start + shift + Int64(index) * 60_000))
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
            model.showChurn(.folded)
        case .foldClosed, .dateLineGone:
            model.showChurn(.hidden)
        case .newLineGone:
            try await store.receipt(room, from: ListsStore.me, at: "$m59")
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
            model.showChurn(.hidden)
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
        let shownBefore = timeline.displayed
        let placesBefore = window.visibleOffsets()
        let putBackBefore = timeline.table.rowViewsPutBack
        var emptyFrames = 0

        // Act
        try await Self.change(test, store: store, model: model)
        await window.run {
            if timeline.table.numberOfRows == 0 {
                emptyFrames += 1
            }
            return timeline.displayed != shownBefore
        }
        let settling = await window.settle(model)
        let misplaced = Self.misplaced(timeline)
        let changed = timeline.displayed != shownBefore
        let emptyUpdates = emptyFrames + settling.updates.filter(\.rows.isEmpty).count
        let placesAfter = window.visibleOffsets(onScreenOnly: false)
        let moved = placesBefore.compactMap { row, place -> String? in
            guard let after = placesAfter[row], abs(after.height - place.height) < 0.5, abs(after.offset - place.offset) > 0.5 else {
                return nil
            }
            return "\(row) from \(place.offset) to \(after.offset)"
        }
        let putBack = timeline.table.rowViewsPutBack - putBackBefore
        window.close()
        await store.release()

        // Assert
        #expect(changed, "the change reached the list")
        #expect(settling.settled && settling.swaps.isEmpty, "\(settling.swaps)")
        #expect(emptyUpdates == 0, "the list showed an update without its rows")
        #expect(misplaced.isEmpty, "row views off their rows: \(misplaced.prefix(4)) (\(putBack) put back)")
        if test.place != .inside {
            #expect(moved.isEmpty && settling.moves.isEmpty, "rows on screen moved: \(moved.prefix(3)) \(settling.moves)")
        }
    }
}
