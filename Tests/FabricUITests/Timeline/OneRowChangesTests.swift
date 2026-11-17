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
                guard let row = rig.window.timeline.displayed.row(target.id) else {
                    return false
                }
                return row != target
            },
            report: { textless += $0 ? 0 : 1 })
        let after = rig.window.timeline.displayed.row(target.id)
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
}
