import AppKit
import FabricAPI
import FabricComponents
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricTestViews
import Testing

@testable import FabricUI

@MainActor
struct DirectoryKeyboardTests {
    /// Return opens a joined room. It must not submit Join or Join All.
    @Test func spaceBrowserHeaderAndRowsFromTheKeyboard() async throws {
        var script = ScriptedRoomGateways.Script()
        script.children = { _ in
            .page(SpaceChildrenPage(children: [DirectoryPointerTests.child("alpha", joined: false), DirectoryPointerTests.child("beta", joined: true)], nextBatch: nil))
        }
        let gateway = ScriptedRoomGateways(script)
        let model = SpaceExplorerModel(space: try RoomId("!lobby:example.org"), browser: gateway, time: ManualTimeSource().timeSource)
        var opened: [RoomId] = []
        let page = SpaceBrowserPageController(model: model, spaceName: "Fabric", topic: nil)
        page.view.frame.size = CGSize(width: 820, height: 640)
        page.openJoined = { opened.append($0) }
        page.close = {}
        let window = DirectoryPointerTests.window(for: page)
        await model.settled()
        DirectoryPointerTests.apply(page, in: window)
        let header = try #require(page.groupHeaderView)
        let rows = page.roomRows

        window.makeFirstResponder(header)
        let headerRing = header.showsKeyboardFocus
        header.keyDown(with: Self.key(.downArrow, in: window))
        let firstRow = try checked(0, of: rows, "the space browser's rows")
        let onRow = (window.firstResponder === firstRow, Self.ring(of: firstRow), !header.showsKeyboardFocus)
        firstRow.keyDown(with: Self.key(.upArrow, in: window))
        let backOnHeader = window.firstResponder === header
        header.keyDown(with: Self.key(.carriageReturn, in: window))
        let collapsed = (page.roomRows.isEmpty, window.firstResponder === page.groupHeaderView, page.groupHeaderView.map(\.showsKeyboardFocus))
        page.groupHeaderView?.keyDown(with: Self.key(.rightArrow, in: window))
        DirectoryPointerTests.apply(page, in: window)
        let expanded = page.roomRows.count
        let newRows = page.roomRows
        window.makeFirstResponder(newRows[0])
        newRows[0].keyDown(with: Self.key(.carriageReturn, in: window))
        newRows[0].keyDown(with: Self.key(.downArrow, in: window))
        newRows[1].keyDown(with: Self.key(.carriageReturn, in: window))
        await model.settled()
        let defaults = (window.defaultButtonCell == nil, TestViews.all(NSButton.self, in: page.view).allSatisfy { $0.keyEquivalent.isEmpty })
        window.close()

        #expect(headerRing)
        #expect(onRow.0 && onRow.1 && onRow.2, "\(onRow)")
        #expect(backOnHeader)
        #expect(collapsed.0 && collapsed.1 && collapsed.2 == true, "\(collapsed)")
        #expect(expanded == 2)
        #expect(opened == [try RoomId("!beta:example.org")])
        #expect(!gateway.asked.contains { $0.hasPrefix("join") }, "\(gateway.asked)")
        #expect(defaults.0 && defaults.1)
    }

    /// A key-down of `special` (or of `characters`) for `window`, handed to a view, never posted.
    static func key(_ special: NSEvent.SpecialKey?, characters: String? = nil, in window: NSWindow) -> NSEvent {
        let text = characters ?? special.flatMap { UnicodeScalar($0.rawValue).map { String(Character($0)) } } ?? ""
        return NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: text,
            charactersIgnoringModifiers: text, isARepeat: false, keyCode: 0)!
    }

    /// Whether `row` shows its keyboard ring as 3.16.6 draws it: 2 pt of `focusRing`, inset 2 pt, radius 6.
    static func ring(of row: RoomRowView) -> Bool {
        row.layoutSubtreeIfNeeded()
        let layer = row.focusRing.layer
        let colour = FabricColor.resolved(.focusRing, in: DesignAppearance(row.effectiveAppearance)).color.cgColor
        return !row.focusRing.isHidden && layer?.borderWidth == 2 && layer?.cornerRadius == 6 && layer?.borderColor == colour
            && row.focusRing.frame == row.bounds.insetBy(dx: 2, dy: 2)
    }
}
