import AppKit
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

@testable import FabricUI

/// The shared controls' hover, pressed and pointer states (the lead's rules of 2026-11-13, DESIGN C67, 3.22.2, 2.10):
/// each state is set through the entry point AppKit's tracking calls (the pointer hover's change, the cell's highlight,
/// the cursor update, a mouse down and up sent to the window), since a test cannot drive AppKit's hover tracking, and
/// what the control then draws or shows is read. Nothing reaches the screen or the real pointer.
@MainActor
struct SharedControlStatesTests {
    /// A content button of each style draws its rest, hovered and pressed fills as `ContentButtonLook` says (outlined and
    /// plain: `rowHover` while hovered, DESIGN C67), each state rendering differently from the others at the fill.
    @Test(arguments: ContentButtonStyle.allCases)
    func contentButtonDrawsItsHoveredAndPressedStates(style: ContentButtonStyle) throws {
        // Arrange
        let button = style == .plain ? ContentButton(symbol: SymbolUse(.xmark, 12), label: "Close") : ContentButton(title: "Try Again", style: style)
        let window = Self.window(holding: button)
        let appearance = button.designAppearance

        // Act
        let rest = (fill: button.layer?.backgroundColor, pixel: try Self.pixel(of: button))
        button.pointerHoverChanged(true)
        let hovered = (fill: button.layer?.backgroundColor, pixel: try Self.pixel(of: button))
        button.highlight(true)
        let pressed = (fill: button.layer?.backgroundColor, pixel: try Self.pixel(of: button))
        button.highlight(false)
        button.pointerHoverChanged(false)
        let after = button.layer?.backgroundColor
        window.close()

        // Assert
        #expect(hovered.fill == ContentButtonLook.fill(of: style, in: .hovered, appearance: appearance)?.cgColor)
        #expect(pressed.fill == ContentButtonLook.fill(of: style, in: .pressed, appearance: appearance)?.cgColor)
        if style.hasEdge || style == .plain {
            #expect(hovered.fill == FabricColor.resolved(.rowHover, in: appearance).color.cgColor)
        }
        #expect(rest.pixel != hovered.pixel && hovered.pixel != pressed.pixel && rest.pixel != pressed.pixel, "\(rest.pixel) \(hovered.pixel) \(pressed.pixel)")
        #expect(after == rest.fill)
    }

    /// Native button tracking can cross the edge both ways without ordinary enter or exit events.
    @Test func heldButtonFollowsTheDragWithoutHoverEvents() throws {
        // Arrange
        let button = ContentButton(title: "Try Again", style: .outlined)
        let window = Self.window(holding: button)
        defer { window.close() }
        let follow = try #require(button.onPressDrag)
        let inside = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        let outside = CGPoint(x: inside.x, y: inside.y + button.bounds.height)
        let entered = try Self.event(.leftMouseDragged, at: inside, in: window)
        let left = try Self.event(.leftMouseDragged, at: outside, in: window)

        // Act
        follow(entered)
        let reached = button.isHovered
        follow(left)
        let cancelled = button.lookState
        follow(entered)
        let back = button.lookState

        // Assert
        #expect(reached)
        #expect(cancelled == .rest)
        #expect(back == .hovered)
    }

    /// Each shared button type shows the pointing hand over it through its cursor update, the arrow while it is disabled
    /// or something lying over it takes the click, and the hand goes on exit; its tracking area asks AppKit for the cursor
    /// updates.
    @Test(arguments: SharedButtonKind.allCases)
    func sharedButtonsShowTheHandWhereAClickActs(kind: SharedButtonKind) throws {
        // Arrange
        let button = kind.make()
        let hand = try #require(SharedButtonKind.hand(of: button))
        var shown: [PointerShape] = []
        hand.cursor.show = { shown.append($0) }
        let window = Self.window(holding: button)
        let middle = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        let event = try Self.event(.mouseMoved, at: middle, in: window)

        // Act
        hand.cursorUpdate(with: event)
        let over = hand.cursor.shown
        hand.mouseExited(with: event)
        button.isEnabled = false
        hand.cursorUpdate(with: event)
        let disabled = hand.cursor.shown
        hand.mouseExited(with: event)
        button.isEnabled = true
        let cover = NSView(frame: try #require(window.contentView).bounds)
        window.contentView?.addSubview(cover)
        hand.cursorUpdate(with: event)
        let covered = hand.cursor.shown
        let asks = button.trackingAreas.contains { $0.owner === hand && $0.options.contains(.cursorUpdate) }
        window.close()

        // Assert
        #expect(over == .pointingHand)
        #expect(disabled == .arrow)
        #expect(covered == .arrow)
        #expect(shown.first == .pointingHand && shown.contains(.arrow))
        #expect(asks)
    }

    /// The link button is underlined while hovered and while pressed, in `link`; set to underline always, it is underlined
    /// at rest.
    @Test func linkButtonUnderlinesWhileHoveredAndPressed() throws {
        // Arrange
        let link = ContentLinkButton(title: "Forgot password?")
        let window = Self.window(holding: link)
        let colour = FabricColor.color(.fixed(.link))

        // Act
        let rest = Self.underline(of: link)
        link.pointerHoverChanged(true)
        let hovered = Self.underline(of: link)
        link.pointerHoverChanged(false)
        let middle = link.convert(CGPoint(x: link.bounds.midX, y: link.bounds.midY), to: nil)
        link.mouseDown(with: try Self.event(.leftMouseDown, at: middle, in: window))
        let pressed = Self.underline(of: link)
        let ink = try AttributedString(link.attributedTitle, including: \.appKit).runs.first?.appKit.foregroundColor
        link.mouseUp(with: try Self.event(.leftMouseUp, at: CGPoint(x: middle.x + 300, y: middle.y), in: window))
        link.underline = .always
        let alwaysAtRest = Self.underline(of: link)
        window.close()

        // Assert
        #expect(rest == nil)
        #expect(hovered == NSUnderlineStyle.single.rawValue)
        #expect(pressed == NSUnderlineStyle.single.rawValue)
        #expect(ink == colour)
        #expect(alwaysAtRest == NSUnderlineStyle.single.rawValue)
    }

    /// A disabled link neither underlines nor keeps a hover it had (DESIGN 3.22.2), and takes the underline back once
    /// enabled and hovered again; a link with a trailing symbol draws it after the title and is wider for it.
    @Test func disabledLinkDoesNotUnderlineAndATrailingSymbolCounts() throws {
        // Arrange
        let link = ContentLinkButton(title: "Create Account…")
        let pullDown = ContentLinkButton(title: "Other Sign-In Options", trailingSymbol: SymbolUse(.chevronDown, 9, .semibold))
        let plain = ContentLinkButton(title: "Other Sign-In Options")
        let window = Self.window(holding: link)

        // Act
        link.pointerHoverChanged(true)
        link.isEnabled = false
        let droppedOnDisable = (link.isHovered, Self.underline(of: link))
        link.pointerHoverChanged(true)
        let hoveredWhileDisabled = (link.isHovered, Self.underline(of: link))
        link.isEnabled = true
        link.pointerHoverChanged(true)
        let enabledAgain = Self.underline(of: link)
        let attachments = try AttributedString(pullDown.attributedTitle, including: \.appKit).runs.filter { $0.appKit.attachment != nil }.count
        window.close()

        // Assert
        #expect(droppedOnDisable.0 == false && droppedOnDisable.1 == nil)
        #expect(hoveredWhileDisabled.0 == false && hoveredWhileDisabled.1 == nil)
        #expect(enabledAgain == NSUnderlineStyle.single.rawValue)
        #expect(attachments == 1)
        #expect(pullDown.intrinsicContentSize.width > plain.intrinsicContentSize.width + 6)
    }

    /// The link button accepts the first mouse in a window that is not key, so AppKit hands it the first click instead of
    /// only making the window key; given that click (its `mouseDown` and `mouseUp`, the entry points the window calls
    /// once it accepts the first mouse) it acts once, and a mouse that comes up outside it does not act. A window that was
    /// never shown delivers no event sent to it, so the test calls those entry points itself.
    @Test func linkButtonActsOnTheFirstClickInAWindowThatIsNotKey() throws {
        // Arrange
        let link = ContentLinkButton(title: "Learn more")
        let recorder = LinkRecorder()
        link.target = recorder
        link.action = #selector(LinkRecorder.followed(_:))
        let window = Self.window(holding: link)
        let middle = link.convert(CGPoint(x: link.bounds.midX, y: link.bounds.midY), to: nil)
        let outside = CGPoint(x: middle.x + 300, y: middle.y + 200)

        // Act
        let accepts = link.acceptsFirstMouse(for: try Self.event(.leftMouseDown, at: middle, in: window))
        let wasKey = window.isKeyWindow
        link.mouseDown(with: try Self.event(.leftMouseDown, at: middle, in: window))
        link.mouseUp(with: try Self.event(.leftMouseUp, at: middle, in: window))
        let afterClick = recorder.count
        link.mouseDown(with: try Self.event(.leftMouseDown, at: middle, in: window))
        link.mouseUp(with: try Self.event(.leftMouseUp, at: outside, in: window))
        window.close()

        // Assert
        #expect(accepts)
        #expect(!wasKey)
        #expect(afterClick == 1)
        #expect(recorder.count == 1)
    }

    /// The shared card replaces AppKit’s tooltip. The composer waits longer for its first hint.
    @Test(.scratchDirectory) func tooltipDelaysMatchTheirSurfaces() throws {
        // Arrange
        let domain = try TestScratch.newDefaultsDomain(named: "tooltip")
        let defaults = try #require(UserDefaults(suiteName: domain))

        // Act
        TooltipDelay.register(in: defaults)
        let delay = defaults.integer(forKey: TooltipDelay.defaultsKey)
        let persisted = defaults.persistentDomain(forName: domain) ?? [:]

        // Assert
        #expect(delay == TooltipDelay.nativeMilliseconds)
        #expect(delay > TooltipDelay.milliseconds)
        #expect(TooltipDelay.milliseconds == 150)
        #expect(MotionToken.tooltipDelay.seconds == 0.15)
        #expect(ComposerToolMotion.tooltipDelay == 0.5)
        #expect(persisted.isEmpty)
    }

    /// A window, never ordered on screen nor key, holding `view` at its centre.
    static func window(holding view: NSView) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        window.contentView = content
        let size = view.frame.size == .zero ? view.fittingSize : view.frame.size
        view.frame = NSRect(x: 100, y: 80, width: max(size.width, 20), height: max(size.height, 20))
        content.addSubview(view)
        window.layoutIfNeeded()
        return window
    }

    /// A mouse event of `type` at `point` in `window`.
    static func event(_ type: NSEvent.EventType, at point: CGPoint, in window: NSWindow) throws -> NSEvent {
        try #require(
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: type == .mouseMoved ? 0 : 1, pressure: type == .leftMouseDown ? 1 : 0))
    }

    /// The colour the button's layer renders 6 pt in from its leading edge at its middle: inside the fill, beyond the edge
    /// and clear of the title.
    static func pixel(of button: NSView) throws -> [CGFloat] {
        let layer = try #require(button.layer)
        let rep = try #require(button.bitmapImageRepForCachingDisplay(in: button.bounds))
        let context = try #require(NSGraphicsContext(bitmapImageRep: rep))
        button.effectiveAppearance.performAsCurrentDrawingAppearance {
            layer.render(in: context.cgContext)
        }
        let x = min(6, rep.pixelsWide - 1)
        let colour = try #require(rep.colorAt(x: x, y: rep.pixelsHigh / 2)?.usingColorSpace(.sRGB))
        return [colour.redComponent, colour.greenComponent, colour.blueComponent, colour.alphaComponent].map { ($0 * 255).rounded() }
    }

    /// The underline style of the link's title, nil without one.
    static func underline(of link: ContentLinkButton) -> Int? {
        let title = try? AttributedString(link.attributedTitle, including: \.appKit)
        return title?.runs.first?.appKit.underlineStyle?.rawValue
    }
}

/// The shared button types that show the hand.
enum SharedButtonKind: CaseIterable, CustomStringConvertible {
    case keyStop
    case content
    case tintedPush
    case link

    var description: String {
        switch self {
        case .keyStop: "KeyStopButton"
        case .content: "ContentButton"
        case .tintedPush: "TintedPushButton"
        case .link: "ContentLinkButton"
        }
    }

    /// A button of the kind.
    @MainActor
    func make() -> NSButton {
        switch self {
        case .keyStop:
            let button = KeyStopButton()
            button.title = "Star"
            button.setFrameSize(NSSize(width: 60, height: 24))
            return button
        case .content: return ContentButton(title: "Cancel", style: .outlined)
        case .tintedPush: return TintedPushButton(title: "Retry", size: .regular, bezelRole: .primaryGreen)
        case .link: return ContentLinkButton(title: "Learn more")
        }
    }

    /// The button's hand.
    @MainActor
    static func hand(of button: NSButton) -> PointerHand? {
        switch button {
        case let link as ContentLinkButton: link.pointerHand
        case let stop as KeyStopButton: stop.pointerHand
        case let content as ContentButton: content.pointerHand
        case let push as TintedPushButton: push.pointerHand
        default: nil
        }
    }
}

/// Counts the link's actions.
@MainActor
final class LinkRecorder: NSObject {
    /// The actions received.
    private(set) var count = 0

    /// The link's action.
    @objc func followed(_ sender: Any?) {
        count += 1
    }
}
