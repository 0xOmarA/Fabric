import AppKit
import FabricUI
import Foundation
import Testing

/// Narrowing the window until the right card takes the conversation card's place never hands the keyboard to the
/// toolbar's search field (A84, DESIGN.md 3.32.5): focus that was in the conversation card goes to the card taking its
/// place, or rests on the window when that card offers nothing to focus.
@MainActor
@Suite struct RightCardStackFocusTests {
    /// A window holding `split`, with an editable field in the conversation card and a search stand-in after it in the
    /// key loop, as the toolbar's field follows the conversation's composer when the loop wraps.
    static func window(
        _ split: MainSplitViewController, conversation: NSTextField, search: NSTextField
    ) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 800), styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentViewController = split
        // The shell gives the split the window's width at every layout; the 1100 pt rule for the list pane reads it.
        split.windowWidth = 1440
        split.listItem.viewController.view.addSubview(search)
        split.conversationItem.viewController.view.addSubview(conversation)
        KeyViewLoop.link([conversation, search], replacing: [])
        window.setContentSize(NSSize(width: 1440, height: 800))
        // The shell gives the split its window's width at each layout; the 1100 pt list rule reads it.
        split.windowWidth = 1440
        window.layoutIfNeeded()
        return window
    }

    /// A pane's view controller over a plain view.
    static func pane(_ view: NSView = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 800))) -> NSViewController {
        let controller = NSViewController()
        controller.view = view
        return controller
    }

    /// An editable field at the top of a pane.
    static func field() -> NSTextField {
        NSTextField(frame: NSRect(x: 8, y: 8, width: 160, height: 22))
    }

    /// The composer had the keyboard; the stacked card shows a field of its own, which takes it.
    @Test func stackingGivesFocusToTheCardTakingTheConversationsPlace() throws {
        // Arrange
        let cardField = Self.field()
        let card = Self.pane()
        card.view.addSubview(cardField)
        let split = MainSplitViewController(list: Self.pane(), conversation: Self.pane(), right: card)
        let composer = Self.field()
        let search = Self.field()
        let window = Self.window(split, conversation: composer, search: search)
        split.showRightCard(true)
        window.layoutIfNeeded()
        window.makeFirstResponder(composer)

        // Act
        window.setContentSize(NSSize(width: 760, height: 480))
        split.windowWidth = 760
        split.fitPanes(width: 760)
        window.layoutIfNeeded()
        let focused = window.firstResponder as? NSView
        window.close()

        // Assert
        #expect(split.rightCardStacked)
        #expect(focused.map { $0 === cardField || $0.isDescendant(of: cardField) } == true)
    }

    /// The composer had the keyboard; the stacked card offers nothing to focus, so the window keeps it rather than the
    /// search field after the composer in the key loop.
    @Test func stackingNeverHandsFocusToTheSearchField() throws {
        // Arrange
        let split = MainSplitViewController(list: Self.pane(), conversation: Self.pane(), right: Self.pane())
        let composer = Self.field()
        let search = Self.field()
        let window = Self.window(split, conversation: composer, search: search)
        split.showRightCard(true)
        window.layoutIfNeeded()
        window.makeFirstResponder(composer)

        // Act
        window.setContentSize(NSSize(width: 760, height: 480))
        split.windowWidth = 760
        split.fitPanes(width: 760)
        window.layoutIfNeeded()
        let responder = window.firstResponder
        window.close()

        // Assert
        #expect(split.rightCardStacked)
        #expect(responder === window)
    }
}
