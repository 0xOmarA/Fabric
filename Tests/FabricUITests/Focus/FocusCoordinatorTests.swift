import AppKit
import FabricCore
import FabricUI
import Testing

/// Keyboard focus (ES 1.8.7, DESKTOP-05): synchronous first responder changes, transient surfaces, typing forwarded
/// from the timeline, and the quick switcher taking every key from the one after ⌘K.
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

    /// Rooms from a fixed list.
    final class FixedRooms: QuickSwitcherSource {
        /// The rooms.
        let rooms: [QuickSwitcherItem]

        /// A source of `rooms`.
        init(rooms: [QuickSwitcherItem]) {
            self.rooms = rooms
        }

        /// The rooms whose title contains the query.
        @concurrent func rooms(matching query: String, limit: Int) async -> [QuickSwitcherItem] {
            Array(rooms.filter { query.isEmpty || $0.title.localizedStandardContains(query) }.prefix(limit))
        }
    }

    /// Carries out the quick switcher command.
    @MainActor
    final class SwitcherCommands: MenuCommandHandling {
        /// The switcher.
        let switcher: QuickSwitcherController
        /// The coordinator.
        let focus: FocusCoordinator

        /// Commands for `switcher` over `focus`.
        init(switcher: QuickSwitcherController, focus: FocusCoordinator) {
            self.switcher = switcher
            self.focus = focus
        }

        /// Only the quick switcher applies.
        func canPerform(_ command: MenuCommand) -> Bool {
            command == .quickSwitcher
        }

        /// Shows the switcher.
        func perform(_ command: MenuCommand) {
            switcher.show(focus: focus)
        }
    }

    /// A key-down event of one character addressed to `window`.
    static func key(_ character: String, in window: NSWindow) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: character,
            charactersIgnoringModifiers: character, isARepeat: false, keyCode: 0)
    }

    /// The ⌘K item of the built main menu.
    static func quickSwitcherItem() -> NSMenuItem? {
        var pending = MainMenuBuilder.build().menu.items
        while let item = pending.popLast() {
            if MenuCommandResponder.command(of: item) == .quickSwitcher {
                return item
            }
            pending += item.submenu?.items ?? []
        }
        return nil
    }

    /// The twenty keys typed right after the ⌘K handler returns all reach the switcher's field, in order, and none
    /// reaches the composer that had focus. Each key is the text system's insertion into whatever is first responder
    /// of the panel when the key arrives, as the panel's key dispatch hands it on, so a field that took focus late or
    /// a composer that kept it would get the keys instead.
    @Test func twentyFastKeysAfterQuickSwitcherAllReachIt() throws {
        // Arrange
        let fixture = FocusWindow()
        defer { fixture.close() }
        fixture.focus.roomOpened(ComposerFixture.room, by: .pointerInList)
        let surfaces = SurfaceRecorder()
        let switcher = QuickSwitcherController(source: FixedRooms(rooms: []), presentation: .offscreen(surfaces))
        defer { switcher.close() }
        let commands = SwitcherCommands(switcher: switcher, focus: fixture.focus)
        let responder = MenuCommandResponder(handler: commands)
        let item = try #require(Self.quickSwitcherItem())
        let typed = "abcdefghijklmnopqrst"

        // Act
        responder.performFabricCommand(item)
        let receivers = typed.map { character in
            let receiver = switcher.panel.firstResponder
            receiver?.insertText(String(character))
            return receiver
        }

        // Assert
        #expect(receivers.allSatisfy { $0 != nil && $0 === switcher.field.currentEditor() })
        #expect(switcher.query == typed)
        #expect(fixture.composer.text.isEmpty)
        #expect(fixture.focus.current == .quickSwitcher)
        #expect(surfaces.isVisible(.quickSwitcher))
    }

    /// Escape in the switcher closes it and gives focus back to the composer that had it.
    @Test func escapeInTheSwitcherReturnsFocusToTheComposer() throws {
        // Arrange
        let fixture = FocusWindow()
        defer { fixture.close() }
        fixture.focus.roomOpened(ComposerFixture.room, by: .pointerInList)
        let surfaces = SurfaceRecorder()
        let switcher = QuickSwitcherController(source: FixedRooms(rooms: []), presentation: .offscreen(surfaces))
        switcher.show(focus: fixture.focus)
        let editor = try #require(switcher.field.currentEditor() as? NSTextView)

        // Act
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))

        // Assert
        #expect(fixture.focus.current == .mainComposer(ComposerFixture.room))
        #expect(fixture.window.firstResponder === fixture.composer.view)
        #expect(!surfaces.isVisible(.quickSwitcher))
        #expect(surfaces.events == [.shown(.quickSwitcher), .hidden(.quickSwitcher)])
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
