import AppKit
import FabricComponents
@testable import FabricAppRole
import FabricCore
import FabricE2EE
import FabricNotify
@testable import FabricPresentation
import FabricUI
import Testing

/// The owner's report of 2026-11-23 (tag owner-1123): the Mentions tab "missed" a mention in a direct message that its
/// sidebar row counted. The tab drew it; what an assistive application (VoiceOver, an outside check) reads of each card
/// was an empty cell, because the list gave each mention a blank cell view in front of the row that draws it.
@MainActor
struct MentionsListAccessibilityTests {
    /// Every mention's row, as AppKit serves it to an assistive application (its one cell), holds an element that reads
    /// its sender, as the sidebar's rows do. Fails if the row's cell is a blank view with no label, as every card's was on develop
    /// 0bdd6ee3fe.
    @Test func everyMentionCardReadsItsSenderToAssistiveApplications() throws {
        // Arrange
        let list = MentionsListViewController(scheduler: FrameScheduler(source: HandFrameSource()), locale: Locale(identifier: "en_US")) { _ in }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentViewController = list
        defer { window.close() }
        let rows = [try Self.row(sender: "@robin:example.org", name: "Robin Oak", id: "$direct:example.org"),
                    try Self.row(sender: "@bob:example.org", name: "Bob Ash", id: "$group:example.org")]

        // Act
        list.apply(rows, older: .none, history: .readable, loaded: true)
        list.view.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        let cells = (0..<min(list.table.numberOfRows, 2)).map { row in
            Self.labels(in: Self.servedCell(row: row, of: list.table)).joined(separator: " | ")
        }

        // Assert
        #expect(cells.count == 2, "\(cells)")
        #expect(cells.first?.contains("Robin Oak") == true, "\(cells)")
        #expect(cells.dropFirst().first?.contains("Bob Ash") == true, "\(cells)")
    }

    /// The element AppKit serves to an assistive application as `row`'s only cell: the cell view `viewFor` gave the row
    /// when there is one, else the row view itself (the sidebar's arrangement, `SidebarListTable`).
    private static func servedCell(row: Int, of table: NSTableView) -> NSView? {
        table.view(atColumn: 0, row: row, makeIfNecessary: true) ?? table.rowView(atRow: row, makeIfNecessary: true)
    }

    /// The labels of `view` and of every accessibility element beneath it, as an assistive application reads them.
    private static func labels(in view: NSView?) -> [String] {
        guard let view else {
            return []
        }
        let own = view.isAccessibilityElement() ? [view.accessibilityLabel() ?? ""].filter { !$0.isEmpty } : []
        return own + view.subviews.flatMap { labels(in: $0) }
    }

    /// A mention row from `sender`, named `name`.
    private static func row(sender: String, name: String, id: String) throws -> MentionRow {
        let event = try EventId(id)
        let room = try RoomId("!nest:example.org")
        let header = EventHeader(
            event: event, sender: try UserId(sender), senderLabel: .named(UserText(name)), authorship: .others,
            timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "09:00", edit: .unedited, reactions: [], thread: .none,
            authenticity: .notEncrypted, senderAvatar: nil)
        return MentionRow(
            id: event, room: room, roomName: nil, time: "09:00", event: .shown(.undecryptable(header, .sentBeforeThisDevice)),
            destination: .event(try AccountKey("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"), room, event, .main))
    }
}
