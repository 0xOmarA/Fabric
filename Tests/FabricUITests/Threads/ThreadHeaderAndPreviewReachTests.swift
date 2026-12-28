import AppKit
import FabricAPI
import FabricCore
import FabricMedia
import FabricPresentation
import FabricStrings
import Foundation
import Testing

@testable import FabricUI

/// The thread card's header and the link preview card react as Slack's do (hover batch B11): ⋮ and close show the
/// pointing hand and take the first click from another app, the preview card takes the first click, and its Hide
/// Preview × shows while it holds keyboard focus. Each state is set through the entry point AppKit calls (the pointer
/// hover's change, the cursor update, focus arriving and leaving) and what the control then draws is read; nothing
/// reaches the screen or the real pointer.
@MainActor
struct ThreadHeaderAndPreviewReachTests {
    @Test(arguments: [false, true])
    func newRepliesStayInTheHeaderAndClearOfTheSubject(stacked: Bool) throws {
        let header = ThreadCardHeader()
        header.stacked = stacked
        header.frame = CGRect(x: 0, y: 0, width: stacked ? 470 : 320, height: ThreadCardHeader.height)
        header.show(ThreadCardContent(
            room: try RoomId("!r:example.org"), root: try EventId("$root"), roomName: "Launch review and final checks",
            kind: .channel, notEncrypted: true, repliesWords: "104 replies"))
        header.showSubject("When is the guide due at the printer?")
        var jumps = 0
        header.onLatest = { jumps += 1 }
        header.offerLatest(onEarlierPage: false, newReplies: 103)
        header.layoutSubtreeIfNeeded()
        let button = header.latest
        #expect(!button.isHidden && button.title.hasSuffix("99+"))
        #expect(button.frame.width >= button.intrinsicContentSize.width)
        #expect(button.accessibilityLabel() == L10n.actionsNewReplies(count: 103))
        #expect(header.bounds.contains(button.frame))
        for view in header.subviews where !view.isHidden && view !== button {
            #expect(!button.frame.intersects(view.frame))
        }
        button.performClick(nil)
        header.offerLatest(onEarlierPage: false, newReplies: 0)
        #expect(jumps == 1 && button.isHidden)
    }

    /// ⋮ and close keep their names for VoiceOver, and the header gives the thread's room as its value, since it draws
    /// no room name.
    @Test func headerButtonsKeepTheirNamesAndTheHeaderNamesTheRoom() throws {
        let header = ThreadCardHeader()
        let window = Self.window(holding: header)
        header.show(ThreadCardContent(room: try RoomId("!r:example.org"), root: try EventId("$root"), roomName: "design-review", kind: .channel, notEncrypted: false, repliesWords: "1 reply"))
        header.layoutSubtreeIfNeeded()

        let names = (header.more.accessibilityLabel(), header.close.accessibilityLabel())
        let value = header.accessibilityValue() as? String
        window.close()

        #expect(names == (L10n.threadCardMore(), L10n.threadCardClose()))
        #expect(value == "design-review")
    }

    /// ⋮ and close show the pointing hand at their middles and take the first click from another app.
    @Test(arguments: ThreadHeaderControl.allCases)
    func headerControlsShowTheHandAndTakeTheFirstClick(control: ThreadHeaderControl) throws {
        let header = ThreadCardHeader()
        let window = Self.window(holding: header)
        header.show(ThreadCardContent(room: try RoomId("!r:example.org"), root: try EventId("$root"), roomName: "design-review", kind: .channel, notEncrypted: false, repliesWords: "1 reply"))
        header.layoutSubtreeIfNeeded()
        let button = control.button(of: header)
        button.pointerHand.cursor.show = { _ in }
        let middle = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        let event = try Self.event(.leftMouseDown, at: middle, in: window)

        let shape = button.pointerHand.shape(at: middle)
        let firstClick = button.acceptsFirstMouse(for: event)
        window.close()

        #expect(!button.isHidden && button.frame.width > 0)
        #expect(shape == .pointingHand)
        #expect(firstClick)
    }

    /// The preview card takes the first click from another app, and its × shows while it holds keyboard focus, hovered
    /// or not, and goes when focus leaves an unhovered card; a hovered card keeps it.
    @Test func previewCardTakesTheFirstClickAndShowsTheCrossOnFocus() throws {
        let preview = try #require(LinkPreview(url: try PreviewURL("https://example.com/a"), body: Data(#"{"og:title":"A page","og:site_name":"Example"}"#.utf8)))
        let card = LinkPreviewCard(preview, image: nil)
        let layout = LinkPreviewCardLayout(card, column: 600)
        let view = LinkPreviewCardView(frame: CGRect(origin: .zero, size: layout.size))
        view.show(card, layout: layout)
        let window = Self.window(holding: view)
        let middle = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)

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

    var description: String {
        switch self {
        case .more: "More"
        case .close: "Close"
        }
    }

    @MainActor
    func button(of header: ThreadCardHeader) -> IconButton {
        switch self {
        case .more: header.more
        case .close: header.close
        }
    }
}
