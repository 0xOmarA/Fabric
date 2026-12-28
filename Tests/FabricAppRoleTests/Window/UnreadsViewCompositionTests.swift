import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStore
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricTestViews
import FabricUI
import Foundation
import Testing

/// View › All Unreads over the production window (Slack's All unreads): the Home list's place shows a group for the
/// conversation with unread messages, its header first and its messages oldest first; Mark as read on the group reads the
/// conversation, which leaves the view; choosing Home ends the view. Every wait runs through the scene.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct UnreadsViewCompositionTests {
    /// Both the sidebar and the unread groups start with a partial page.
    /// The total is account-wide, and reaching the end opens no conversation.
    @Test func theEmptyPaneAndAllUnreadsReachTheSameRooms() async throws {
        let count = 68
        let open = try await OpenWindow.launch(rooms: count, messages: 1)
        let window = open.window
        await open.scene.settle { window.pane.tabContent?.view is TextStateView }
        let pane = try #require(window.pane.tabContent?.view as? TextStateView)
        let title = pane.bodyLabel?.stringValue.replacingOccurrences(of: "\u{00A0}", with: " ")
        #expect(title == L10n.emptyPaneUnreadMany(count: count))
        #expect(open.session.list.displayed.count < count)

        window.router.perform(.showAllUnreads, sender: nil)
        let list = try #require(window.unreadsList)
        await open.scene.settle { !list.entries.isEmpty }
        let last = try #require(list.entries.indices.last)
        list.table.selectRowIndexes(IndexSet(integer: last), byExtendingSelection: false)
        list.table.scrollRowToVisible(last)
        let selected = list.selectedGroup
        await open.scene.settle { list.model?.content.displayed?.groups.count == count }
        #expect(Set(list.model?.content.displayed?.groups.map(\.id) ?? []) == Set(open.rooms))
        #expect(list.selectedGroup == selected && selected != nil)
        #expect(open.session.shownRoom == nil)
        await open.close()
    }

    /// The conversation with unread messages.
    static let room = try! RoomId("!room1:fabric.test")

    /// The view shows the conversation's group, Mark as read empties it and leaves the conversation read, and Home ends it.
    @Test func allUnreadsGroupsTheUnreadMessagesAndMarkAsReadClearsAGroup() async throws {
        let unread = (0..<3).map { index in
            SceneMessage.text("$u\(index):fabric.test", in: Self.room, body: "unread \(index)", at: 1_700_000_400_000 + Int64(index) * 1_000)
        }
        let open = try await OpenWindow.launch(rooms: 2, extra: unread)
        let window = open.window

        window.router.perform(.showAllUnreads, sender: nil)
        await open.scene.settle { window.unreadsList?.entries.contains { Self.isHeader($0, of: Self.room) } == true }
        let list = try #require(window.unreadsList)
        let lines = list.entries.compactMap(Self.line)
        let header = try #require(list.entries.firstIndex { Self.isHeader($0, of: Self.room) })
        let labels = (1...3).map { offset in
            let cell = list.table.view(atColumn: 0, row: header + offset, makeIfNecessary: true)
                ?? list.table.rowView(atRow: header + offset, makeIfNecessary: true)
            return TestViews.all(NSView.self, in: cell)
                .filter { $0.isAccessibilityElement() && $0.accessibilityRole() == .button }
                .compactMap { $0.accessibilityLabel() }
        }
        let host = try #require(window.window)
        host.makeFirstResponder(list.table)
        list.table.selectRowIndexes(IndexSet(integer: header), byExtendingSelection: false)
        list.markSelectedGroupRead()
        await open.scene.settle { window.unreadsList?.entries.contains { Self.isHeader($0, of: Self.room) } == false }
        let unreadAfter = try await Self.mainUnread(open)
        let stayedInList = host.firstResponder === list.keyboardTarget && window.searchField.driver.panel.isHidden
        window.router.perform(.showMessagesScope, sender: nil)
        await open.scene.settle { window.unreadsList == nil }
        let ended = window.unreadsList == nil && !open.session.listView.showsUnreads
        await open.close()

        #expect(Array(lines.drop { $0 != "room:\(Self.room.rawValue)" }.prefix(4)) == [
            "room:\(Self.room.rawValue)", "$u0:fabric.test", "$u1:fabric.test", "$u2:fabric.test",
        ])
        for (index, buttons) in labels.enumerated() {
            #expect(buttons.count == 1)
            #expect(buttons.first?.localizedCaseInsensitiveContains("alice") == true)
            #expect(buttons.first?.contains("unread \(index)") == true)
        }
        #expect(unreadAfter == .exact(0))
        #expect(stayedInList)
        #expect(ended)
    }

    static func isHeader(_ entry: UnreadsListViewController.Entry, of room: RoomId) -> Bool {
        if case .header(let group, _) = entry { group.id == room } else { false }
    }

    /// A line as text: `room:<id>` for a header, the event ID for a message.
    static func line(_ entry: UnreadsListViewController.Entry) -> String? {
        switch entry {
        case .header(let group, _): "room:\(group.id.rawValue)"
        case .message(let row): row.id.rawValue
        }
    }

    /// The conversation's stored main unread count.
    static func mainUnread(_ open: OpenWindow) async throws -> UnreadCount? {
        let room = Self.room
        return try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) -> UnreadCount? in
            guard case .counted(let counts) = try UnreadRead.counts(of: room, account: AppScene.me, in: snapshot) else {
                return nil
            }
            return counts.main.unread
        }
    }
}
