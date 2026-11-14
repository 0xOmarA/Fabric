import AppKit
import FabricAPI
import FabricCore
import FabricMedia
import FabricPresentation
import FabricStrings
import Foundation
import Testing

@testable import FabricUI

/// The thread card's header and the link preview card react as Slack's do (hover batch B11): the header's room name is a
/// link to the root, ⋮, close and the room name show the pointing hand and take the first click from another app, the
/// preview card takes the first click, and its Hide Preview × shows while it holds keyboard focus. Each state is set
/// through the entry point AppKit calls (the pointer hover's change, the cursor update, focus arriving and leaving) and
/// what the control then draws is read; nothing reaches the screen or the real pointer.
@MainActor
struct ThreadHeaderAndPreviewReachTests {
    /// The room's name is a link in `headerSecondary`: underlined while hovered and not after the pointer leaves, and a
    /// click on it asks for the root; VoiceOver reads it as a link with the room's name, ⋮ and close keep their names.
    @Test func roomNameIsALinkToTheRoot() throws {
        // Arrange
        let header = ThreadCardHeader()
        let window = Self.window(holding: header)
        header.show(ThreadCardContent(room: try RoomId("!r:example.org"), root: try EventId("$root"), roomName: "design-review", kind: .channel, notEncrypted: false, repliesWords: "1 reply"))
        header.layoutSubtreeIfNeeded()
        var shown = 0
        header.onShowRoot = { shown += 1 }

        // Act
        let rest = header.room.isUnderlined
        header.room.pointerHoverChanged(true)
        let hovered = header.room.isUnderlined
        header.room.pointerHoverChanged(false)
        let left = header.room.isUnderlined
        header.room.performClick(nil)
        let names = (header.more.accessibilityLabel(), header.close.accessibilityLabel())
        window.close()

        // Assert
        #expect(header.room.title == "# design-review")
        #expect(!rest && hovered && !left)
        #expect(shown == 1)
        #expect(header.room.cell?.accessibilityRole() == .link)
        #expect(names == (L10n.threadCardMore(), L10n.threadCardClose()))
    }

    /// ⋮, close and the room's name show the pointing hand at their middles and take the first click from another app.
    @Test(arguments: ThreadHeaderControl.allCases)
    func headerControlsShowTheHandAndTakeTheFirstClick(control: ThreadHeaderControl) throws {
        // Arrange
        let header = ThreadCardHeader()
        let window = Self.window(holding: header)
        header.show(ThreadCardContent(room: try RoomId("!r:example.org"), root: try EventId("$root"), roomName: "design-review", kind: .channel, notEncrypted: false, repliesWords: "1 reply"))
        header.layoutSubtreeIfNeeded()
        let button = control.button(of: header)
        button.pointerHand.cursor.show = { _ in }
        let middle = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        let event = try Self.event(.leftMouseDown, at: middle, in: window)

        // Act
        let shape = button.pointerHand.shape(at: middle)
        let firstClick = button.acceptsFirstMouse(for: event)
        window.close()

        // Assert
        #expect(!button.isHidden && button.frame.width > 0)
        #expect(shape == .pointingHand)
        #expect(firstClick)
    }

    /// The preview card takes the first click from another app, and its × shows while it holds keyboard focus, hovered
    /// or not, and goes when focus leaves an unhovered card; a hovered card keeps it.
    @Test func previewCardTakesTheFirstClickAndShowsTheCrossOnFocus() throws {
        // Arrange
        let preview = try #require(LinkPreview(url: try PreviewURL("https://example.com/a"), body: Data(#"{"og:title":"A page","og:site_name":"Example"}"#.utf8)))
        let card = LinkPreviewCard(preview, image: nil)
        let layout = LinkPreviewCardLayout(card, column: 600)
        let view = LinkPreviewCardView(frame: CGRect(origin: .zero, size: layout.size))
        view.show(card, layout: layout)
        let window = Self.window(holding: view)
        let middle = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)

        // Act
        let firstClick = view.acceptsFirstMouse(for: try Self.event(.leftMouseDown, at: middle, in: window))
        let atRest = view.hideButton.image != nil
        _ = view.hideButton.becomeFirstResponder()
        let focused = view.hideButton.image != nil
        _ = view.hideButton.resignFirstResponder()
        let unfocused = view.hideButton.image != nil
        view.setHovering(true)
        _ = view.hideButton.becomeFirstResponder()
        _ = view.hideButton.resignFirstResponder()
        let hoveredAfterFocus = view.hideButton.image != nil
        let label = view.hideButton.accessibilityLabel()
        window.close()

        // Assert
        #expect(firstClick)
        #expect(!atRest)
        #expect(focused)
        #expect(!unfocused)
        #expect(hoveredAfterFocus)
        #expect(label == L10n.linkPreviewHide())
    }

    /// A window, never shown nor key, holding `view` at its top leading corner.
    static func window(holding view: NSView) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 200))
        window.contentView = content
        view.frame = NSRect(x: 0, y: 200 - max(view.frame.height, 51), width: 640, height: max(view.frame.height, 51))
        content.addSubview(view)
        window.layoutIfNeeded()
        return window
    }

    /// A mouse event of `type` at `point` in `window`.
    static func event(_ type: NSEvent.EventType, at point: CGPoint, in window: NSWindow) throws -> NSEvent {
        try #require(
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 1, pressure: 1))
    }
}

/// The thread card header's clickable controls.
enum ThreadHeaderControl: CaseIterable, CustomStringConvertible {
    case more
    case close
    case room

    var description: String {
        switch self {
        case .more: "More"
        case .close: "Close"
        case .room: "room name"
        }
    }

    /// The control in `header`.
    @MainActor
    func button(of header: ThreadCardHeader) -> KeyStopButton {
        switch self {
        case .more: header.more
        case .close: header.close
        case .room: header.room
        }
    }
}
