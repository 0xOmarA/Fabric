import AppKit
import FabricCore
import FabricUI
import Testing

/// Keyboard focus (ES 1.8.7, DESKTOP-05): synchronous first responder changes, transient surfaces, typing forwarded
/// from the timeline, the sidebar's search field taking every key from the one after ⌘G, and the overlay composer.
@MainActor
@Suite
struct FocusCoordinatorTests {
    /// A window with a room list, a timeline and a composer, registered with a coordinator.
    @MainActor
    final class FocusWindow {
        /// The window.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: true)
        /// The room list.
        let list = FocusableView()
        /// The timeline.
        let timeline = FocusableView()
        /// The composer.
        let composer = ComposerHarness()
        /// The coordinator.
        let focus = FocusCoordinator()

        /// Builds and registers everything for `ComposerFixture.room`.
        init() {
            window.isReleasedWhenClosed = false
            let content = NSStackView(views: [list, timeline, composer.view])
            window.contentView = content
            focus.register(list, as: .roomList, in: window)
            focus.register(timeline, as: .timeline(ComposerFixture.room), in: window)
            focus.register(composer.view, as: .mainComposer(ComposerFixture.room), in: window)
        }

        /// Closes the window.
        func close() {
            window.close()
        }
    }

    /// A view that takes focus.
    final class FocusableView: NSView {
        /// It accepts first responder.
        override var acceptsFirstResponder: Bool { true }
    }

    /// The shell's commands of this fixture: Search focuses the search field; nothing else applies.
    @MainActor
    final class SearchCommands: MenuCommandHandling {
        /// The coordinator.
        let focus: FocusCoordinator

        /// Commands over `focus`.
        init(focus: FocusCoordinator) {
            self.focus = focus
        }

        /// Only Search applies.
        func canPerform(_ command: MenuCommand) -> Bool {
            command == .search
        }

        /// Focuses the search field.
        func perform(_ command: MenuCommand) {
            focus.focus(.searchField)
        }
    }

    /// A key-down event of one character addressed to `window`.
    static func key(_ character: String, in window: NSWindow) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: character,
            charactersIgnoringModifiers: character, isARepeat: false, keyCode: 0)
    }

    /// The ⌘G item of the built menu bar.
    static func searchItem() -> NSMenuItem? {
        var pending = MainMenuBuilder.build(bindings: ShortcutBindings()).menu.items
        while let item = pending.popLast() {
            if item.action == FabricMenuAction.searchConversations.selector {
                return item
            }
            pending += item.submenu?.items ?? []
        }
        return nil
    }

    /// ⌘G makes the toolbar's search field first responder inside the shortcut's handler (DESIGN.md 3.3.6, 3.6,
    /// CR-W14-5), so the twenty keys typed right after it all reach the field, in order, and none reaches the composer
    /// that had focus. The fixture's field stands in for the toolbar's `NSSearchToolbarItem` field, which lays out only
    /// in a shown window.
    @Test func commandGFocusesTheToolbarSearchFieldInsideTheShortcut() throws {
        // Arrange
        let fixture = FocusWindow()
        defer { fixture.close() }
        let field = NSSearchField(frame: NSRect(x: 0, y: 0, width: 200, height: 28))
        fixture.window.contentView?.addSubview(field)
        fixture.focus.register(field, as: .searchField, in: fixture.window)
        fixture.focus.roomOpened(ComposerFixture.room, by: .pointerInList)
        let commands = SearchCommands(focus: fixture.focus)
        let shell = MenuCommandResponder(handler: commands)
        let router = FabricMenuRouter()
        router.register(shell, for: MenuCommandResponder.answered)
        let item = try #require(Self.searchItem())
        let typed = "abcdefghijklmnopqrst"

        // Act
        let delivery = router.perform(.searchConversations, sender: item)
        let ownerAfterShortcut = fixture.focus.current
        for character in typed {
            if let event = Self.key(String(character), in: fixture.window) {
                fixture.window.sendEvent(event)
            }
        }

        // Assert
        #expect(item.keyEquivalent == "g")
        #expect(item.keyEquivalentModifierMask == .command)
        #expect(delivery == .delivered)
        #expect(ownerAfterShortcut == .searchField)
        #expect(field.stringValue == typed)
        #expect(fixture.composer.text.isEmpty)
    }

    /// The reply overlay's composer takes focus over the main composer; closing the overlay gives the main composer its
    /// focus back (CR-W14-5's `.overlayComposer`), and closing an overlay that no longer holds focus leaves focus alone.
    @Test func overlayComposerFocusIsRestoredOnClose() throws {
        // Arrange
        let fixture = FocusWindow()
        defer { fixture.close() }
        let overlay = FocusableView()
        fixture.window.contentView?.addSubview(overlay)
        let root = try EventId("$root:fabric.test")
        let owner = FocusOwner.overlayComposer(ComposerFixture.room, root: root)
        fixture.focus.register(overlay, as: owner, in: fixture.window)
        fixture.focus.roomOpened(ComposerFixture.room, by: .pointerInList)

        // Act
        fixture.focus.push(owner)
        let during = fixture.window.firstResponder
        let closed = fixture.focus.close(owner)
        let after = fixture.window.firstResponder
        let closedAgain = fixture.focus.close(owner)

        // Assert
        #expect(owner.isComposer)
        #expect(during === overlay)
        #expect(closed == .focused)
        #expect(after === fixture.composer.view)
        #expect(fixture.focus.current == .mainComposer(ComposerFixture.room))
        #expect(closedAgain == .notRegistered)
        #expect(fixture.window.firstResponder === fixture.composer.view)
    }

    /// A pointer click opens the room into its composer; Return on a row keeps focus in the list.
    @Test func pointerFocusesTheComposerAndKeyboardKeepsTheList() {
        // Arrange
        let fixture = FocusWindow()
        defer { fixture.close() }

        // Act
        fixture.focus.roomOpened(ComposerFixture.room, by: .keyboardInList)
        let afterKeyboard = fixture.window.firstResponder
        fixture.focus.roomOpened(ComposerFixture.room, by: .pointerInList)
        let afterPointer = fixture.window.firstResponder

        // Assert
        #expect(afterKeyboard === fixture.list)
        #expect(afterPointer === fixture.composer.view)
    }

    /// Typing while the timeline has focus moves focus to the composer with the first character included.
    @Test func typingInTheTimelineReachesTheComposerFirstCharacterIncluded() throws {
        // Arrange
        let fixture = FocusWindow()
        defer { fixture.close() }
        fixture.focus.roomOpened(ComposerFixture.room, by: .pointerInList)
        fixture.focus.focus(.timeline(ComposerFixture.room))
        let event = try #require(Self.key("h", in: fixture.window))
        let command = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: fixture.window.windowNumber, context: nil, characters: "c", charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8))

        // Act
        let commandForward = fixture.focus.forwardTyping(command)
        let forward = fixture.focus.forwardTyping(event)

        // Assert
        #expect(commandForward == .notForwarded)
        #expect(forward == .forwarded)
        #expect(fixture.composer.text == "h")
        #expect(fixture.window.firstResponder === fixture.composer.view)
    }

    /// A composer under a hidden view (a locked account's page hides the conversation, DESIGN.md 3.20.6) takes no focus
    /// and no typing: AppKit would make it first responder and type into it, out of sight.
    @Test func aComposerThatIsNotDrawnTakesNoFocusAndNoTyping() throws {
        // Arrange
        let fixture = FocusWindow()
        defer { fixture.close() }
        fixture.focus.roomOpened(ComposerFixture.room, by: .pointerInList)
        fixture.focus.focus(.timeline(ComposerFixture.room))
        let event = try #require(Self.key("h", in: fixture.window))
        fixture.window.contentView?.isHidden = true

        // Act
        let focused = fixture.focus.focus(.mainComposer(ComposerFixture.room))
        let forward = fixture.focus.forwardTyping(event)

        // Assert
        #expect(focused == .notRegistered)
        #expect(forward == .notForwarded)
        #expect(fixture.composer.text == "")
        #expect(fixture.window.firstResponder !== fixture.composer.view)
    }

    /// A sheet pushed over the composer takes focus; dismissing it returns focus to the composer.
    @Test func transientSurfaceRestoresThePreviousOwner() {
        // Arrange
        let fixture = FocusWindow()
        defer { fixture.close() }
        let sheetField = FocusableView()
        fixture.window.contentView?.addSubview(sheetField)
        fixture.focus.register(sheetField, as: .transient(.sheet), in: fixture.window)
        fixture.focus.roomOpened(ComposerFixture.room, by: .pointerInList)

        // Act
        fixture.focus.push(.transient(.sheet))
        let during = fixture.window.firstResponder
        fixture.focus.returnToPrevious()

        // Assert
        #expect(during === sheetField)
        #expect(fixture.window.firstResponder === fixture.composer.view)
        #expect(fixture.focus.current == .mainComposer(ComposerFixture.room))
    }
}
