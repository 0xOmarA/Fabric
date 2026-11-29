import AppKit
import Testing

@testable import FabricUI

/// A replacement bar's action looks disabled while it is (an invitation's Join on its way disables Decline, Block… and
/// Accept): drawn in a window, the disabled primary's middle is not its enabled green, and a disabled ordinary action's
/// title is drawn at under 0.6 of its enabled strength, in light and dark.
@MainActor
struct ComposerBarButtonDisabledTests {
    /// The colour at the middle of `button`'s left padding, where only its fill is drawn, as the window draws it.
    static func fill(of button: ComposerBarButton, enabled: Bool, appearance: NSAppearance.Name) throws -> NSColor {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 60), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: appearance)
        window.contentView?.addSubview(button)
        button.frame = NSRect(x: 10, y: 10, width: 120, height: ComposerBarButton.height)
        button.isEnabled = enabled
        window.contentView?.layoutSubtreeIfNeeded()
        let rep = try #require(button.bitmapImageRepForCachingDisplay(in: button.bounds))
        button.cacheDisplay(in: button.bounds, to: rep)
        let colour = try #require(rep.colorAt(x: Int(ComposerBarButton.height / 2 * rep.size.width / button.bounds.width), y: rep.pixelsHigh / 2))
        button.removeFromSuperview()
        return try #require(colour.usingColorSpace(.sRGB))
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
