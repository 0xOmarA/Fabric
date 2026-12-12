import AppKit
import Testing

@testable import FabricUI

/// A replacement bar's action looks disabled while it is (an invitation's Join on its way disables Decline, Block… and
/// Accept): drawn in a window, the disabled primary's middle is not its enabled green, and a disabled ordinary action's
/// title is drawn at under 0.6 of its enabled strength, in light and dark.
@MainActor
struct ComposerBarButtonDisabledTests {
    /// The colour at the middle of `button`'s left padding, where only its fill is drawn, as the window draws it.
    static func fill(of button: ComposerBarButton, enabled: Bool, appearance: NSAppearance.Name, hovered: Bool = false) throws -> NSColor {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 60), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: appearance)
        window.contentView?.addSubview(button)
        button.frame = NSRect(x: 10, y: 10, width: 120, height: ComposerBarButton.height)
        button.isEnabled = enabled
        button.pointerHoverChanged(hovered)
        window.contentView?.layoutSubtreeIfNeeded()
        let rep = try #require(button.bitmapImageRepForCachingDisplay(in: button.bounds))
        button.cacheDisplay(in: button.bounds, to: rep)
        let colour = try #require(rep.colorAt(x: Int(ComposerBarButton.height / 2 * rep.size.width / button.bounds.width), y: rep.pixelsHigh / 2))
        button.removeFromSuperview()
        return try #require(colour.usingColorSpace(.sRGB))
    }

    /// Both buttons respond to the pointer while enabled and stay visibly disabled during submission.
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua], [true, false])
    func hoverFollowsAvailability(appearance: NSAppearance.Name, forward: Bool) throws {
        let button = ComposerBarButton(title: forward ? "Accept" : "Decline", forward: forward)
        let resting = try Self.fill(of: button, enabled: true, appearance: appearance)
        let hovered = try Self.fill(of: button, enabled: true, appearance: appearance, hovered: true)
        let disabled = try Self.fill(of: button, enabled: false, appearance: appearance)
        let busy = try Self.fill(of: button, enabled: false, appearance: appearance, hovered: true)
        #expect(Self.distance(resting, hovered) > 0.01 || abs(resting.alphaComponent - hovered.alphaComponent) > 0.01)
        #expect(disabled == busy)
    }

    /// Accept (the primary) and Decline (an ordinary action) each draw differently disabled than enabled.
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func aDisabledBarActionLooksDisabled(appearance: NSAppearance.Name) throws {
        // Arrange
        let accept = ComposerBarButton(title: "Accept", forward: true)
        let decline = ComposerBarButton(title: "Decline", forward: false)

        // Act
        let acceptEnabled = try Self.fill(of: accept, enabled: true, appearance: appearance)
        let acceptDisabled = try Self.fill(of: accept, enabled: false, appearance: appearance)
        let declineEnabled = try Self.titleAlpha(of: decline, enabled: true, appearance: appearance)
        let declineDisabled = try Self.titleAlpha(of: decline, enabled: false, appearance: appearance)

        // Assert
        #expect(Self.distance(acceptEnabled, acceptDisabled) > 0.1, "Accept's fill \(acceptEnabled) enabled, \(acceptDisabled) disabled")
        #expect(declineEnabled == 1 && declineDisabled < 0.6, "Decline's title alpha \(declineEnabled) enabled, \(declineDisabled) disabled")
    }

    /// The alpha of the colour `button` gives its title, enabled or not, in a window of `appearance`.
    static func titleAlpha(of button: ComposerBarButton, enabled: Bool, appearance: NSAppearance.Name) throws -> CGFloat {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 60), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: appearance)
        window.contentView?.addSubview(button)
        button.isEnabled = enabled
        let title = try AttributedString(button.attributedTitle, including: \.appKit)
        let colour = try #require(title.runs.first?.appKit.foregroundColor)
        button.removeFromSuperview()
        return colour.alphaComponent
    }

    /// The largest difference of two colours' channels.
    static func distance(_ a: NSColor, _ b: NSColor) -> CGFloat {
        max(abs(a.redComponent - b.redComponent), abs(a.greenComponent - b.greenComponent), abs(a.blueComponent - b.blueComponent))
    }
}
