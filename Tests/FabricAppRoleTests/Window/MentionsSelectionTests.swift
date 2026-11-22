import AppKit
@testable import FabricAppRole
import FabricCore
import FabricE2EE
import FabricNotify
@testable import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Testing

/// The selected mention stays selected as the list changes around it (B-86).
@MainActor
struct MentionsSelectionTests {
    /// A newer mention arriving above the selected one moves the selection with it, so Return still opens it; once the
    /// selected mention leaves the list nothing is selected.
    @Test func anArrivingMentionKeepsTheSelectedOne() throws {
        // Arrange
        let pine = try Self.row(id: "$pine:example.org")
        let birch = try Self.row(id: "$birch:example.org")
        let ash = try Self.row(id: "$ash:example.org")
        var opened: [Destination] = []
        let list = MentionsListViewController(scheduler: FrameScheduler(source: HandFrameSource()), locale: Locale(identifier: "en_US")) {
            opened.append($0)
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentViewController = list
        defer { window.close() }
        list.apply([pine, birch], older: .none, history: .readable, loaded: true)
        list.view.layoutSubtreeIfNeeded()
        list.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)

        // Act
        list.apply([ash, pine, birch], older: .none, history: .readable, loaded: true)
        list.view.layoutSubtreeIfNeeded()
        let moved = list.table.selectedRow
        let returned = try checkedRow(moved, of: list.table.numberOfRows, "the selected mention after the arrival")
        list.table.onReturn(returned)
        list.apply([ash, birch], older: .none, history: .readable, loaded: true)
        let afterRemoval = list.table.selectedRow

        // Assert
        #expect(moved == 1)
        #expect(opened == [pine.destination])
        #expect(afterRemoval == -1)
    }

    /// A fixture mention in one room, from one sender, with the event `id`.
    private static func row(id: String) throws -> MentionRow {
        let event = try EventId(id)
        let room = try RoomId("!grove:example.org")
        let header = EventHeader(
            event: event, sender: try UserId("@wren:example.org"), senderLabel: .named(UserText("Wren")), authorship: .others,
            timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "09:00", edit: .unedited, reactions: [], thread: .none,
            authenticity: .notEncrypted, senderAvatar: nil)
        return MentionRow(
            id: event, room: room, roomName: nil, time: "09:00", event: .shown(.undecryptable(header, .sentBeforeThisDevice)),
            destination: .event(try AccountKey("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"), room, event, .main))
    }
}
