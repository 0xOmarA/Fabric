import AppKit
import FabricAppRole
import FabricCore
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Keyboard focus through the production window (DESIGN.md 3.0, 3.3.6, 3.29.8): F6 and ⇧F6 move between the rail, the
/// list, the conversation card, the right card and the composer, passing over a region that is not drawn; Tab and ⇧Tab
/// walk one closed key-view loop through the regions.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct WindowFocusOrderTests {
    /// With a conversation shown and the right card open on its threads, F6 from the composer visits the rail's account
    /// tile, the list, the transcript, the right card and the composer again, and ⇧F6 the same regions backwards; with
    /// the right card closed F6 passes over it. Each F6 is a key-down sent to the window, which no view sees.
    @Test func f6CyclesTheFiveRegions() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 2)
        try await open.showRoomWithRows(open.rooms[0])
        open.window.perform(.threads)
        let window = try #require(open.window.window)
        let composer = try #require(open.window.pane.composer?.textView)
        let rightCardOpen = open.window.split.isRightCardShown
        window.makeFirstResponder(composer)

        // Act
        let forward = try Self.press(.forward, times: 5, in: window, reading: open.window)
        let backward = try Self.press(.backward, times: 5, in: window, reading: open.window)
        let railFocus = try Self.press(.forward, times: 1, in: window, reading: open.window)
        let railResponder = window.firstResponder
        let listFocus = try Self.press(.forward, times: 1, in: window, reading: open.window)
        let listResponder = window.firstResponder
        let listOwner = open.window.focus.current
        open.window.split.showRightCard(false)
        window.makeFirstResponder(composer)
        let withoutRightCard = try Self.press(.forward, times: 4, in: window, reading: open.window)
        await open.close()

        // Assert
        #expect(rightCardOpen)
        #expect(forward == [.rail, .list, .conversation, .rightCard, .composer])
        #expect(backward == [.rightCard, .conversation, .list, .rail, .composer])
        #expect(railFocus == [.rail])
        #expect(railResponder === open.window.shell.rail.accountTile)
        #expect(listFocus == [.list])
        #expect(listResponder === open.session.list.table)
        #expect(listOwner == .roomList)
        #expect(withoutRightCard == [.rail, .list, .conversation, .composer])
    }

    /// With no conversation shown, F6 from the list passes over the conversation card and the composer, which draw no
    /// transcript or field, and comes back to the list through the rail.
    @Test func f6PassesOverRegionsThatAreNotDrawn() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let window = try #require(open.window.window)
        window.makeFirstResponder(open.session.list.table)

        // Act
        let visited = try Self.press(.forward, times: 2, in: window, reading: open.window)
        await open.close()

        // Assert
        #expect(visited == [.rail, .list])
    }

    /// While an input method has marked text in the composer, F6 and ⇧F6 are the input method's (the Japanese one
    /// converts to hiragana with F6), so focus stays in the composer and the composition stays as it is (3.29.8, C103);
    /// once the composition is committed, F6 moves focus again. No input method runs in a test process, so the two keys
    /// reach AppKit's key bindings, whose `noop:` no responder takes: AppKit's beep for each, which the beep guard
    /// records instead of playing, as the Mac beeps when an input method leaves F6 alone.
    @Test func f6LeavesAComposingComposerAlone() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 2)
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window)
        let composer = try #require(open.window.pane.composer?.textView)
        window.makeFirstResponder(composer)
        composer.setMarkedText("にほんご", selectedRange: NSRange(location: 4, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))

        // Act
        let ((forward, backward), beeps) = try AppKitBeeps.expecting {
            (try Self.press(.forward, times: 1, in: window, reading: open.window), try Self.press(.backward, times: 1, in: window, reading: open.window))
        }
        let responder = window.firstResponder
        let marked = composer.hasMarkedText() ? composer.markedRange() : nil
        let text = composer.string
        composer.unmarkText()
        let committed = try Self.press(.forward, times: 1, in: window, reading: open.window)
        await open.close()

        // Assert
        #expect(forward == [.composer])
        #expect(backward == [.composer])
        #expect(beeps == Array(repeating: "AppKit beeped: a noop: command nobody handled at FabricAppRole.MainWindowController, the end of the responder chain", count: 2))
        #expect(responder === composer)
        #expect(marked == NSRange(location: 0, length: 4))
        #expect(text == "にほんご")
        #expect(committed == [.rail])
    }

    /// Tab from the composer walks a closed key-view loop in reading order: the toolbar's search field, the list (its
    /// header's scope button, then its rows), the transcript and the composer again; ⇧Tab walks it back. Neither stops
    /// at the scope button, a custom control that passes Tab on. Each Tab is a key-down sent to the window, so each view answers it as it
    /// does for the person: the composer moves focus on, a table selects the next key view, the toolbar's search field
    /// ends its editing.
    @Test func tabWalksAClosedLoopThroughTheRegions() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 2)
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window)
        let composer = try #require(open.window.pane.composer?.textView)
        window.makeFirstResponder(composer)
        let tab = try #require(Self.tab(backward: false, in: window))
        let backtab = try #require(Self.tab(backward: true, in: window))

        // Act
        var responders: [String] = []
        let forward = Self.walk(in: window, from: composer, reading: open.window) { window in
            window.sendEvent(tab)
            responders.append(window.firstResponder.map { "\(type(of: $0))" } ?? "none")
        }
        window.makeFirstResponder(composer)
        var backResponders: [String] = []
        let backward = Self.walk(in: window, from: composer, reading: open.window) { window in
            window.sendEvent(backtab)
            backResponders.append(window.firstResponder.map { "\(type(of: $0))" } ?? "none")
        }
        await open.close()

        // Assert
        #expect(forward.last == .composer, "\(responders)")
        #expect(Self.regions(forward.dropLast()) == [nil, .list, .conversation], "\(responders)")
        #expect(backward.last == .composer, "\(backResponders)")
        #expect(Self.regions(forward.dropLast()) == Array(Self.regions(backward.dropLast()).reversed()), "\(forward) \(backward)")
    }

    /// A key-down of Tab, or of ⇧Tab when `backward`, addressed to `window`.
    static func tab(backward: Bool, in window: NSWindow) -> NSEvent? {
        let character = backward ? "\u{19}" : "\t"
        return NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: backward ? [.shift] : [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: 48)
    }

    /// Presses F6 (or ⇧F6) `times` times, reading the focused region after each.
    static func press(_ direction: FocusDirection, times: Int, in window: NSWindow, reading controller: MainWindowController) throws -> [FocusRegion?] {
        let modifiers: NSEvent.ModifierFlags = direction == .forward ? [.function] : [.function, .shift]
        let f6 = String(UnicodeScalar(UInt32(NSF6FunctionKey)).map(Character.init) ?? " ")
        var visited: [FocusRegion?] = []
        for _ in 0..<times {
            let event = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                    characters: f6, charactersIgnoringModifiers: f6, isARepeat: false, keyCode: 97))
            window.sendEvent(event)
            visited.append(controller.focusedRegion)
        }
        return visited
    }

    /// The regions focus passes through as `step` moves it from `start` until it is back on `start`, at most 60 steps.
    static func walk(in window: NSWindow, from start: NSView, reading controller: MainWindowController, step: (NSWindow) -> Void) -> [FocusRegion?] {
        var visited: [FocusRegion?] = []
        for _ in 0..<60 {
            step(window)
            if visited.last != .some(controller.focusedRegion) {
                visited.append(controller.focusedRegion)
            }
            if window.firstResponder === start {
                break
            }
        }
        return visited
    }

    /// `visited` with consecutive repeats folded.
    static func regions(_ visited: ArraySlice<FocusRegion?>) -> [FocusRegion?] {
        visited.reduce(into: []) { folded, region in
            if folded.last != .some(region) {
                folded.append(region)
            }
        }
    }
}
