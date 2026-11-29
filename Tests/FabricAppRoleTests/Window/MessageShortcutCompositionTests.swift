import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Testing

/// The message keyboard commands reach the same production actions as the menus.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MessageShortcutCompositionTests {
    /// Delete on a focused own message asks before recording its redaction. The test waits for that record, not for the
    /// window's commands to end: Delete follows its redaction to the server's answer to say a refusal (N28M-28), and
    /// this bench never sends it.
    @Test func deleteShortcutUsesTheMessageConfirmation() async throws {
        // Arrange
        let bench = try await WindowBench.launch(rooms: 1, extra: [TimelineActionsTests.own("$own:fabric.test", body: "keyboard")])
        let room = try #require(bench.open.rooms.first)
        try await bench.open.showRoomWithRows(room)
        let timeline = bench.window.timeline
        let window = try #require(bench.window.window as? ShellWindow)
        let row = try #require(timeline.displayed.firstIndex { TimelineActionsTests.isOwnMessage($0) })
        try #require(window.makeFirstResponder(timeline.table))
        timeline.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        await bench.scene.settle { window.shortcuts.canPerform(MessageShortcuts.delete.id) }
        let key = try Self.event("\u{7f}", code: 51, in: window)
        let selected = try EventId("$own:fabric.test")

        // Act
        bench.scene.prompts.confirmation = .cancelled
        try #require(window.makeFirstResponder(nil))
        _ = AppKitBeeps.expecting { window.sendEvent(key) }
        _ = await bench.scene.rest()
        try #require(window.makeFirstResponder(timeline.table))
        window.sendEvent(key)
        _ = await bench.scene.rest()
        let afterCancel = try await bench.commands(of: RedactCommand.self)
        bench.scene.prompts.confirmation = .confirmed
        window.sendEvent(key)
        await bench.scene.settle(untilAsync: { ((try? await bench.commands(of: RedactCommand.self)) ?? []).count == 1 })
        let afterConfirmation = try await bench.commands(of: RedactCommand.self)
        let questions = bench.scene.prompts.confirmations.map(\.confirmTitle)
        await bench.close()

        // Assert
        #expect(questions == [AppCopy.deleteConfirm, AppCopy.deleteConfirm])
        #expect(afterCancel.isEmpty)
        #expect(afterConfirmation.map(\.room) == [room])
        #expect(afterConfirmation.map(\.target) == [.event(selected)])
    }

    /// The whole-account action confirms and clears rooms outside the selected list section.
    @Test func shiftEscapeConfirmsTheAccountWideRead() async throws {
        // Arrange
        let bench = try await WindowBench.launch(rooms: 2, messages: 1)
        let window = try #require(bench.window.window as? ShellWindow)
        let key = try Self.event("\u{1b}", code: 53, modifiers: [.shift], in: window)
        let expected = Set(bench.open.rooms)
        let before = try await bench.commands(of: MarkRoomReadCommand.self).count

        // Act
        bench.scene.prompts.confirmation = .cancelled
        window.sendEvent(key)
        _ = await bench.scene.rest()
        let cancelled = try await bench.commands(of: MarkRoomReadCommand.self).count
        bench.scene.prompts.confirmation = .confirmed
        window.sendEvent(key)
        _ = await bench.scene.rest()
        let confirmed = try await bench.commands(of: MarkRoomReadCommand.self)
        let questions = bench.scene.prompts.confirmations.count
        await bench.close()

        // Assert
        #expect(cancelled == before)
        #expect(Set(confirmed.dropFirst(before).map(\.room)) == expected)
        #expect(questions == 2)
    }

    /// A local key event addressed to the test window.
    private static func event(
        _ characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags = [], in window: ShellWindow
    ) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }
}
