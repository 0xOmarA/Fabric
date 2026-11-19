import AppKit
import FabricCore
import FabricPresentation
import FabricStore
@testable import FabricSync
import FabricTestScratchTesting
@testable import FabricUI
import Foundation
import Testing

/// The other updates that change one message (the "where else" of the send that redrew the list, owner 2026-11-17):
/// an edit, a reaction and a deletion each change the row of their message and no other row; the edited and the
/// reacted row keep their view and draw their text in every frame; a deleted message takes the removed row's cell, its
/// own row only.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct OneRowChangesTests {
    /// What arrives about the message, as the server sends it.
    enum Change: String, CaseIterable, CustomTestStringConvertible {
        /// An edit of its text.
        case edit
        /// A reaction to it.
        case reaction
        /// Its removal.
        case deletion

        var testDescription: String { rawValue }

        /// The event that makes the change to `target`.
        func event(on target: EventId, in room: RoomId) -> ListsMessage {
            switch self {
            case .edit:
                ListsMessage(
                    "$change", in: room, from: ListsStore.alice, type: "m.room.message",
                    content: #"{"msgtype":"m.text","body":"* edited","m.new_content":{"msgtype":"m.text","body":"edited"},"m.relates_to":{"rel_type":"m.replace","event_id":"\#(target.rawValue)"}}"#,
                    at: SendKeepsRowsTests.now.milliseconds)
            case .reaction:
                ListsMessage(
                    "$change", in: room, from: ListsStore.alice, type: "m.reaction",
                    content: #"{"m.relates_to":{"rel_type":"m.annotation","event_id":"\#(target.rawValue)","key":"👍"}}"#, at: SendKeepsRowsTests.now.milliseconds)
            case .deletion:
                ListsMessage(
                    "$change", in: room, from: ListsStore.alice, type: "m.room.redaction", content: #"{"redacts":"\#(target.rawValue)"}"#,
                    at: SendKeepsRowsTests.now.milliseconds)
            }
        }
    }

    /// One change to Alice's message on screen, three rows above the newest: only its row changes, in place unless
    /// its cell changes, and an edited or reacted row draws text in every frame.
    @Test(arguments: Change.allCases)
    func aChangeToOneMessageChangesOnlyItsRow(_ change: Change) async throws {
        // Arrange
        let rig = try await SendRig.make()
        let target = try #require(rig.window.timeline.displayed.dropLast(3).last { $0.shownEvent?.rawValue.hasPrefix("$w") == true && TimelineRowHeader.header(of: $0.content)?.authorship == .others })
        let event = try #require(target.shownEvent)
        let view = rig.window.timeline.shownRowView(of: target.id)
        rig.alsoExempt = [target.id]

        // Act
        try await rig.store.sync([change.event(on: event, in: SendKeepsRowsTests.room)])
        var textless = 0
        let moment = await rig.drive(
            "\(change)", watching: event,
            until: {
                guard let row = TimelineItem.row(target.id, in: rig.window.timeline.displayed) else {
                    return false
                }
                return row != target
            },
            report: { textless += $0 ? 0 : 1 })
        let after = TimelineItem.row(target.id, in: rig.window.timeline.displayed)
        let viewAfter = rig.window.timeline.shownRowView(of: target.id)
        await rig.close()

        // Assert
        #expect(moment.findings.isEmpty, "\(moment)")
        #expect(after != nil && after != target)
        switch change {
        case .edit, .reaction:
            #expect(view != nil && view === viewAfter)
            #expect(textless == 0)
        case .deletion:
            #expect(after.map { if case .redacted = $0.content { true } else { false } } == true)
        }
    }

    /// A replacement above the rows on screen: the account's own sent message, named by its transaction, scrolled
    /// above the viewport by newer messages and then deleted, becomes its removal line, a row of another kind and
    /// height. Every row on screen keeps its view, its configuration and its pixels where it now sits, and every loaded
    /// row view lies on its row after each frame (the transcript puts row views back after an update, `placeRowViews`).
    @Test func deletingTheOwnSentMessageAboveTheScreenLeavesEveryRowViewOnItsRow() async throws {
        // Arrange
        let rig = try await SendRig.make()
        _ = try await rig.send(order: .answerFirst)
        try await rig.store.sync((0..<20).map { index in
            ListsMessage("$newer\(index)", in: SendKeepsRowsTests.room, from: ListsStore.alice, body: "newer \(index)", at: SendKeepsRowsTests.now.milliseconds + Int64(index + 1) * 1_000)
        })
        _ = await rig.drive("newer messages") { rig.window.timeline.displayed.contains { $0.shownEvent?.rawValue == "$newer19" } }
        let sentRow = TimelineRowID.item(.outgoing(rig.transaction))
        let index = try #require(rig.window.timeline.index(of: sentRow))
        let viewport = rig.window.timeline.scrollView.contentView.documentVisibleRect
        let above = rig.window.timeline.table.rect(ofRow: index).maxY <= viewport.minY

        // Act
        rig.checksSendRow = false
        try await rig.store.sync([Change.deletion.event(on: rig.event, in: SendKeepsRowsTests.room)])
        var offTheirRows: [String] = []
        let moment = await rig.drive(
            "deletion above", watching: nil,
            until: {
                let table = rig.window.timeline.table
                table.enumerateAvailableRowViews { view, row in
                    if view.frame != table.rect(ofRow: row) {
                        offTheirRows.append("row \(row) drawn at \(view.frame), its row at \(table.rect(ofRow: row))")
                    }
                }
                return TimelineItem.row(sentRow, in: rig.window.timeline.displayed).map { if case .redacted = $0.content { true } else { false } } == true
            })
        await rig.close()

        // Assert
        #expect(above, "the sent message was not above the viewport")
        #expect(moment.findings.isEmpty, "\(moment)")
        #expect(offTheirRows.isEmpty, "\(offTheirRows.prefix(3))")
    }
}
