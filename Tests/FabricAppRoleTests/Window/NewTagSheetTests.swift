import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Tags › New Tag… in the production window (DESIGN 3.4.6, C-270): the New Tag sheet, not a generic prompt; Return with
/// an empty name adds nothing and keeps the sheet; a name equal to an existing tag's adds that tag as the account has it;
/// any other name is added trimmed with `u.`.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct NewTagSheetTests {
    /// The sheet opens with its field; spaces and Return keep it and add nothing; " work " adds the account's bare
    /// `work`; "Reading" adds `u.Reading`; each Add closes the sheet.
    @Test func newTagAddsTheExistingTagOrAUserTag() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2) { scene, account in
            try await scene.tag(try RoomId("!room0:fabric.test"), ["work"], in: account.key)
        }
        await open.waitUntilOwned()
        let list = open.session.list
        await open.scene.settle {
            list.rows.contains { $0.id == .room(open.rooms[0], .userTag("work")) } && list.rows.contains { $0.id == .room(open.rooms[1], .rooms) }
        }
        let plain = try #require(list.rows.first { $0.id == .room(open.rooms[1], .rooms) })

        // Act
        let empty = try await Self.answer("   ", for: plain, in: open)
        let keptOpen = open.window.form != nil
        open.window.closeForm()
        let existing = try await Self.answer(" work ", for: plain, in: open)
        let first = try await RoomActionsCompositionTests.waitForTagEdits(1, open, open.rooms[1])
        let closedAfterAdd = open.window.form == nil
        let fresh = try await Self.answer("Reading", for: plain, in: open)
        let both = try await RoomActionsCompositionTests.waitForTagEdits(2, open, open.rooms[1])
        await open.close()

        // Assert
        #expect(empty && existing && fresh, "the New Tag sheet with its Name field opened each time")
        #expect(keptOpen)
        #expect(first == [.roomTags(open.rooms[1], .add(.unknown("work"), nil))])
        #expect(closedAfterAdd)
        #expect(both.last == .roomTags(open.rooms[1], .add(.unknown("u.Reading"), nil)))
    }

    /// Opens `row`'s Tags › New Tag…, types `name` into its field as an assistive application does and confirms it as
    /// Return does; whether the New Tag sheet opened with its field.
    static func answer(_ name: String, for row: SidebarRow, in open: OpenWindow) async throws -> Bool {
        let items = open.session.list.rowMenu(row)?.items
        let tags = NavigationShortcuts.SidebarAction.tagMenu.command.id
        let add = NavigationShortcuts.SidebarAction.newTag.command.id
        let menu = try #require(items?.first { $0.identifier?.rawValue == tags }?.submenu)
        menu.performActionForItem(at: try #require(menu.items.firstIndex { $0.identifier?.rawValue == add }))
        guard let form = open.window.form, case .newTag = form.kind else {
            return false
        }
        form.window.contentView?.layoutSubtreeIfNeeded()
        guard let field = Self.field(in: form.window.contentView) else {
            return false
        }
        field.setAccessibilityValue(name)
        await Self.turns(3)
        _ = field.accessibilityPerformConfirm()
        await Self.turns(3)
        return true
    }

    /// `count` turns of the main queue, for SwiftUI to apply what the field was told.
    private static func turns(_ count: Int) async {
        for _ in 0..<count {
            await withCheckedContinuation { (turn: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { turn.resume() }
            }
        }
    }

    /// The first editable text field under `view`.
    static func field(in view: NSView?) -> NSTextField? {
        for subview in view?.subviews ?? [] {
            if let field = subview as? NSTextField, field.isEditable {
                return field
            }
            if let found = field(in: subview) {
                return found
            }
        }
        return nil
    }
}
