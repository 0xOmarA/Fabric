import AppKit
import FabricAPI
import FabricAppRole
import FabricComponents
import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The details answer the pointer in the production windows (the audit's batch B14): in a room's details sheet, the
/// pointer over a pressable card row's middle lights that row and no other, by the window's own hit test, and the pointer
/// leaving drops it (the card's shared tracker reads the pointer from the test, as no test moves the real one); in a one-to-one conversation's profile panel, in the main window's flipped layout, the pointer over
/// each of the profile's buttons and the header's close reaches that control and lights it. Each event goes to the
/// tracking areas the controls installed, as AppKit hands them; nothing reaches the screen or the real pointer.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct DetailsPointerCompositionTests {
    /// The sheet's About rows and the panel's buttons light where the pointer is, in the real windows.
    @Test func detailsControlsLightUnderThePointerInTheRealWindows() async throws {
        // Arrange
        let carol = try UserId("@carol:fabric.test")
        let direct = try RoomId("!carol-direct:fabric.test")
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.transport.answer(.get, RoomLinksCompositionTests.syncPath, status: 200, body: RoomLinksCompositionTests.directChatResponse(direct, with: carol))
        }
        await open.scene.settle { open.session.listModel.content.items.contains { $0.id == direct && $0.directness == .direct } }
        let window = open.window
        try await open.show(open.rooms[0])
        await open.scene.settle { window.headerFacts != nil }
        window.perform(.toggleInspector)
        await open.commandsSettled()
        let sheetWindow = try #require(window.details.sheetWindow)
        sheetWindow.layoutIfNeeded()
        sheetWindow.contentView?.layoutSubtreeIfNeeded()
        let cards = Self.descendants(of: try #require(sheetWindow.contentView)).compactMap { $0 as? DetailsCardView }.filter { !$0.isHiddenOrHasHiddenAncestor }
        let pressable = cards.flatMap { card in card.rowViews.filter { $0.rowCommand != nil }.map { (card, $0) } }

        // Act
        var sheetResults: [(row: String, lit: [String])] = []
        for (card, row) in pressable {
            let point = row.convert(CGPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil)
            card.hover.pointerSource = { point }
            let event = try Self.event(at: point, in: sheetWindow)
            for area in card.trackingAreas where area.options.contains(.mouseMoved) {
                (area.owner as? NSResponder)?.mouseMoved(with: event)
            }
            sheetResults.append((row.title.stringValue, cards.flatMap(\.rowViews).filter(\.isHovered).map(\.title.stringValue)))
            for area in card.trackingAreas where area.options.contains(.mouseEnteredAndExited) {
                (area.owner as? NSResponder)?.mouseExited(with: event)
            }
        }
        let afterSheet = cards.flatMap(\.rowViews).filter(\.isHovered).count
        window.perform(.toggleInspector)
        await open.commandsSettled()
        try await open.show(direct)
        await open.scene.settle { window.headerFacts?.joinedMembers.count == 2 }
        window.perform(.toggleInspector)
        await open.commandsSettled()
        let main = try #require(window.window)
        main.layoutIfNeeded()
        let content = try #require(main.contentView)
        content.layoutSubtreeIfNeeded()
        let views = Self.descendants(of: content)
        let body = try #require(views.compactMap { $0 as? ProfileBodyView }.first)
        let header = try #require(views.compactMap { $0 as? ProfilePanelHeaderView }.first)
        var panelResults: [(control: String, reached: Bool, lit: Bool)] = []
        for button in body.buttons where button.isEnabled {
            let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            try Self.enter(button, at: point, in: main)
            panelResults.append((button.accessibilityLabel() ?? "", button.receivesClick(at: point), Self.lit(button)))
        }
        let close = header.close
        let closePoint = close.convert(CGPoint(x: close.bounds.midX, y: close.bounds.midY), to: nil)
        try Self.enter(close, at: closePoint, in: main)
        panelResults.append(("close", close.receivesClick(at: closePoint), close.isHovered))
        let flipped = content.isFlipped
        await open.close()

        // Assert
        #expect(!pressable.isEmpty, "the sheet's About tab has pressable rows")
        for result in sheetResults {
            #expect(result.lit == [result.row], "pointer over \(result.row) lit \(result.lit)")
        }
        #expect(afterSheet == 0)
        #expect(flipped, "the main window's content is flipped")
        #expect(!body.buttons.isEmpty)
        for result in panelResults {
            #expect(result.reached && result.lit, "\(result.control): reached \(result.reached), lit \(result.lit)")
        }
    }

    /// A pointer-moved event at `point` (window coordinates) in `window`.
    static func event(at point: CGPoint, in window: NSWindow) throws -> NSEvent {
        try #require(
            NSEvent.mouseEvent(
                with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 0, pressure: 0))
    }

    /// Hands `view`'s enter-and-exit tracking areas the pointer entering at `point`, as AppKit does.
    static func enter(_ view: NSView, at point: CGPoint, in window: NSWindow) throws {
        let event = try event(at: point, in: window)
        for area in view.trackingAreas where area.options.contains(.mouseEnteredAndExited) {
            (area.owner as? NSResponder)?.mouseEntered(with: event)
        }
    }

    /// Every view under `view`.
    static func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    /// Whether a profile button shows its hovered face, whichever kit button it is.
    private static func lit(_ button: NSButton) -> Bool {
        if let content = button as? ContentButtonView {
            return content.isHovering
        }
        return (button as? DetailsPillButton)?.lookState == .hovered
    }
}
