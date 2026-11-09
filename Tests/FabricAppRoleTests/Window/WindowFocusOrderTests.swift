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
        #expect(open.window.focus.current == .roomList)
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

    /// Tab from the composer walks a closed key-view loop that reaches the list, the transcript and the composer, in
    /// reading order, and ⇧Tab walks it back.
    @Test func tabWalksAClosedLoopThroughTheRegions() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 2)
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window)
        let composer = try #require(open.window.pane.composer?.textView)
        window.makeFirstResponder(composer)

        // Act
        let forward = Self.walk(in: window, from: composer, reading: open.window) { $0.selectNextKeyView(nil) }
        let backward = Self.walk(in: window, from: composer, reading: open.window) { $0.selectPreviousKeyView(nil) }
        await open.close()

        // Assert
        Issue.record("forward \(forward) backward \(backward)")
        #expect(forward.last == .composer)
        #expect(Set(forward).isSuperset(of: [.list, .conversation, .composer]))
        #expect(backward.last == .composer)
        #expect(Self.regions(forward.dropLast()) == Array(Self.regions(backward.dropLast()).reversed()))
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
