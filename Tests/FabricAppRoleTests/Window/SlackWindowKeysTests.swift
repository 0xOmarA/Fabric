import AppKit
import FabricAPI
@testable import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricTextLayout
import FabricUI
import Testing

/// Slack's window keys pressed as a person presses them: where they act, in the message box, under an open sheet and
/// with Settings in front. A key goes first to the window that has the keyboard, then to the menu bar, whose items are
/// enabled from that window's responders, as AppKit delivers a key equivalent.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SlackWindowKeysTests {
    /// ⌘J shows the first unread message of the conversation, also from the message box, and does nothing to the main
    /// window under a sheet or with Settings in front.
    @Test func commandJJumpsToTheFirstUnreadOnlyFromTheMainWindow() async throws {
        // Arrange
        Self.takers = []
        let open = try await OpenWindow.launch(rooms: 1, messages: 3)
        open.session.open(open.rooms[0], origin: .keyboard)
        let main = try #require(open.window.window)
        let composer = try #require(open.window.pane.composer?.textView)
        let first = try EventId("$m0-0:fabric.test")
        let key = MenuKeyEquivalent("j", [.command])
        let jumped = { open.scene.milestones.milestones.filter { $0 == .navigated(.event(open.account.key, open.rooms[0], first)) }.count }

        // Act
        let underSheet = try await Self.underSheet(of: open) { sheet in try Self.press(key, in: sheet, open: open) }
        let afterSheet = jumped()
        let inSettings = try Self.inSettings(of: open) { settings in try Self.press(key, in: settings, open: open) }
        let afterSettings = jumped()
        main.makeFirstResponder(composer)
        let fromBox = try Self.press(key, in: main, open: open)
        await open.commandsSettled()
        let afterBox = jumped()
        await open.close()

        // Assert
        #expect(!underSheet && afterSheet == 0, "\(Self.takers)")
        #expect(!inSettings && afterSettings == 0, "\(Self.takers)")
        #expect(fromBox && afterBox == 1, "\(Self.takers)")
    }

    /// ⌥⇧↓ and ⌥⇧↑ open the next and previous unread conversation, also from the message box, whose draft stays; under a
    /// sheet or with Settings in front they leave the shown conversation alone.
    @Test func optionShiftArrowsStepThroughUnreadConversationsOnlyFromTheMainWindow() async throws {
        // Arrange
        Self.takers = []
        let open = try await OpenWindow.launch(rooms: 3, messages: 0, unreadIn: [0, 2])
        await open.commandsSettled()
        open.session.open(open.rooms[1], origin: .keyboard)
        let main = try #require(open.window.window)
        let down = MenuKeyEquivalent(MenuKeyEquivalent.downArrow, [.option, .shift])
        let up = MenuKeyEquivalent(MenuKeyEquivalent.upArrow, [.option, .shift])

        // Act
        let underSheet = try await Self.underSheet(of: open) { sheet in try Self.press(down, in: sheet, open: open) }
        let afterSheet = open.session.shownRoom
        let inSettings = try Self.inSettings(of: open) { settings in try Self.press(down, in: settings, open: open) }
        let afterSettings = open.session.shownRoom
        let composer = try #require(open.window.pane.composer?.textView)
        main.makeFirstResponder(composer)
        composer.insertText("draft", replacementRange: NSRange(location: NSNotFound, length: 0))
        let next = try Self.press(down, in: main, open: open)
        await open.commandsSettled()
        let afterNext = open.session.shownRoom
        let previous = try Self.press(up, in: main, open: open)
        await open.commandsSettled()
        let afterPrevious = open.session.shownRoom
        let order = open.session.list.displayed.map { "\($0.id.rawValue) \($0.badge)" }
        open.session.open(open.rooms[1], origin: .keyboard)
        await open.commandsSettled()
        _ = await open.scene.settleEnding { open.window.pane.composer?.textView.string == "draft" }
        let draft = open.window.pane.composer?.textView.string
        await open.close()

        // Assert
        #expect(!underSheet && afterSheet == open.rooms[1], "\(Self.takers)")
        #expect(!inSettings && afterSettings == open.rooms[1], "\(Self.takers)")
        #expect(next && afterNext == open.rooms[2], "\(Self.takers)")
        #expect(previous && afterPrevious == open.rooms[0], "\(Self.takers) landed \(String(describing: afterPrevious)) in \(order)")
        #expect(draft == "draft", "\(Self.takers)")
    }

    /// ⌘+, ⌘- and ⌘0 step the text size and restore it, also from the message box, and change nothing under a sheet
    /// or with Settings in front.
    @Test func commandPlusMinusAndZeroSizeTheTextOnlyFromTheMainWindow() async throws {
        // Arrange
        Self.takers = []
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        open.session.open(open.rooms[0], origin: .keyboard)
        let main = try #require(open.window.window)
        let size = { open.scene.preferences.textSize.points }
        let initial = size()
        let bigger = MenuKeyEquivalent("+", [.command])
        let equals = MenuKeyEquivalent("=", [.command])
        let smaller = MenuKeyEquivalent("-", [.command])
        let actual = MenuKeyEquivalent("0", [.command])

        // Act
        let underSheet = try await Self.underSheet(of: open) { sheet in try Self.press(bigger, in: sheet, open: open) }
        let afterSheet = size()
        let inSettings = try Self.inSettings(of: open) { settings in try Self.press(bigger, in: settings, open: open) }
        let afterSettings = size()
        let composer = try #require(open.window.pane.composer?.textView)
        main.makeFirstResponder(composer)
        let tookBigger = try Self.press(bigger, in: main, open: open)
        let afterBigger = size()
        let tookEquals = try Self.press(equals, in: main, open: open)
        let afterEquals = size()
        let tookActual = try Self.press(actual, in: main, open: open)
        let afterActual = size()
        let tookSmaller = try Self.press(smaller, in: main, open: open)
        let afterSmaller = size()
        await open.close()

        // Assert
        #expect(!underSheet && afterSheet == initial, "\(Self.takers)")
        #expect(!inSettings && afterSettings == initial, "\(Self.takers)")
        #expect(tookBigger && afterBigger == initial + 1, "\(Self.takers)")
        #expect(tookEquals && afterEquals == TextSizeSteps.points.first { $0 > afterBigger }, "\(Self.takers) \(afterEquals)")
        #expect(tookActual && afterActual == initial, "\(Self.takers)")
        #expect(tookSmaller && afterSmaller == initial - 1, "\(Self.takers)")
    }

    /// ⌘[ and ⌘] go back and forward through the conversations the window showed, also from the message box; under a
    /// sheet or with Settings in front they leave the shown conversation alone.
    @Test func commandBracketsRetraceHistoryOnlyFromTheMainWindow() async throws {
        // Arrange
        Self.takers = []
        let open = try await OpenWindow.launch(rooms: 3)
        open.session.open(open.rooms[0], origin: .keyboard)
        open.session.open(open.rooms[1], origin: .keyboard)
        open.session.open(open.rooms[2], origin: .keyboard)
        await open.commandsSettled()
        let main = try #require(open.window.window)
        let back = MenuKeyEquivalent("[", [.command])
        let forward = MenuKeyEquivalent("]", [.command])

        // Act
        let underSheet = try await Self.underSheet(of: open) { sheet in try Self.press(back, in: sheet, open: open) }
        let afterSheet = open.session.shownRoom
        let inSettings = try Self.inSettings(of: open) { settings in try Self.press(back, in: settings, open: open) }
        let afterSettings = open.session.shownRoom
        let composer = try #require(open.window.pane.composer?.textView)
        main.makeFirstResponder(composer)
        let tookBack = try Self.press(back, in: main, open: open)
        await open.commandsSettled()
        let afterBack = open.session.shownRoom
        main.makeFirstResponder(open.session.list.table)
        let tookForward = try Self.press(forward, in: main, open: open)
        await open.commandsSettled()
        let afterForward = open.session.shownRoom
        await open.close()

        // Assert
        #expect(!underSheet && afterSheet == open.rooms[2], "\(Self.takers)")
        #expect(!inSettings && afterSettings == open.rooms[2], "\(Self.takers)")
        #expect(tookBack && afterBack == open.rooms[1], "\(Self.takers)")
        #expect(tookForward && afterForward == open.rooms[2], "\(Self.takers)")
    }

    /// What took each key this test pressed, for the failure messages: "<key> in <window>: <taker>".
    static var takers: [String] = []

    /// Delivers `key` as AppKit does: to `window` first, then to the menu bar item with that key (shown, or hidden and
    /// answering its key, as a command's further keys are), whose target AppKit
    /// finds from `window`'s keyboard holder, then `window`'s delegate, then for a sheet its parent window's holder and
    /// delegate, then the application and its delegate, and which that target enables. Whether anything took it.
    static func press(_ key: MenuKeyEquivalent, in window: NSWindow, open: OpenWindow) throws -> Bool {
        let event = try #require(ConversationMenuTests.key(key.key, key.modifiers.mask, in: window))
        let place = window === open.window.window ? "main" : window.sheetParent != nil ? "sheet" : String(describing: type(of: window))
        if window.performKeyEquivalent(with: event) {
            takers.append("\(key.display) in \(place): the window")
            return true
        }
        let sweep = MenuSweep(window: open.window)
        for entry in sweep.entries(from: window.firstResponder)
        where (!entry.hidden || entry.item.allowsKeyEquivalentWhenHidden) && MenuKeyEquivalent(of: entry.item) == key {
            guard let action = entry.item.action, let target = Self.target(of: entry.item, action: action, from: window),
                  MenuSweep.enables(target, entry.item) else { continue }
            if NSApp.sendAction(action, to: target, from: entry.item) {
                takers.append("\(key.display) in \(place): \(entry.path) → \(type(of: target))")
                return true
            }
        }
        takers.append("\(key.display) in \(place): nothing")
        return false
    }

    /// The object AppKit sends `item`'s `action` to while `window` has the keyboard.
    static func target(of item: NSMenuItem, action: Selector, from window: NSWindow) -> AnyObject? {
        if let target = item.target {
            return target.responds(to: action) ? target : nil
        }
        var chain: [AnyObject] = []
        for holder in [window, window.sheetParent].compactMap(\.self) {
            var current: NSResponder? = holder.firstResponder ?? holder
            while let next = current {
                chain.append(next)
                current = next.value(forKey: "nextResponder") as? NSResponder
            }
            if let delegate = holder.delegate { chain.append(delegate) }
        }
        chain.append(NSApplication.shared)
        if let delegate = NSApplication.shared.delegate { chain.append(delegate) }
        return chain.first { $0.responds(to: action) }
    }

    /// Runs `body` with Join Room's sheet open on the main window, then closes it.
    static func underSheet(of open: OpenWindow, _ body: (NSWindow) throws -> Bool) async throws -> Bool {
        open.scene.transport.answer(.get, "/_matrix/client/v3/publicRooms", status: 200, body: #"{"chunk":[]}"#)
        _ = await RoomFormsCompositionTests.form(in: open) { $0.perform(.joinRoom) }
        let sheet = try #require(open.window.form?.window)
        let taken = try body(sheet)
        open.window.closeForm()
        _ = await open.scene.settleEnding { open.window.form == nil }
        return taken
    }

    /// Runs `body` with the Settings window holding the keyboard, then closes it.
    static func inSettings(of open: OpenWindow, _ body: (NSWindow) throws -> Bool) throws -> Bool {
        open.window.openSettings(.appearance)
        let settings = try #require(open.window.settings?.window)
        let taken = try body(settings)
        settings.close()
        return taken
    }
}
