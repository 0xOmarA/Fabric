import AppKit
import FabricComponents
import Testing

/// Slack's actions bar over a hovered row of its list with previews (C34), measured on the reference Slack's DMs view
/// (2026-12-05): the box 8 pt under the row's top and 12 pt in from its trailing edge, 4 pt of padding round 32 pt
/// buttons, ringed 1 pt outside its edge; the view reaches 4 pt past the box, and only the box takes clicks.
@MainActor
struct RowActionsBarTests {
    /// One button makes Slack's 40 pt square, two its 72 by 40 bar; the view reaches 4 pt past the box on every side.
    @Test func boxStandsWhereSlacksDoes() {
        // Arrange
        let row = NSRect(x: 0, y: 0, width: 317, height: 74)

        // Act
        let one = RowActionsBarMetrics.box(buttons: 1, inRow: row)
        let two = RowActionsBarMetrics.box(buttons: 2, inRow: row)

        // Assert
        #expect(one == NSRect(x: 265, y: 8, width: 40, height: 40))
        #expect(two == NSRect(x: 233, y: 8, width: 72, height: 40))
        #expect(RowActionsBarMetrics.frame(around: one) == NSRect(x: 261, y: 4, width: 48, height: 48))
    }

    /// A row can lay out its hidden actions before it has a size. Insetting that frame used to give the
    /// buttons infinite origins, which Auto Layout clamped and logged even on the first room open.
    @Test func anUnmeasuredBarKeepsFiniteButtonsAndRecoversOnHover() {
        let button = NSView()
        let bar = RowActionsBar(buttons: [button], fill: .black, ring: .white)
        bar.layout()
        let unmeasured = button.frame
        bar.setFrameSize(NSSize(width: 6, height: 6))
        let collapsed = button.frame
        bar.setFrameSize(NSSize(width: 48, height: 48))
        let visible = button.frame
        bar.setFrameSize(.zero)
        bar.setFrameSize(NSSize(width: 48, height: 48))

        #expect(unmeasured == .zero && collapsed == .zero)
        #expect(visible == NSRect(x: 8, y: 8, width: 32, height: 32))
        #expect(button.frame == visible)
    }

    /// The buttons stand side by side inside the box's padding. A point on a button reaches it; one on the box between
    /// them reaches the bar, which keeps the click; one in the reach round the box passes through.
    @Test func buttonsFillTheBoxAndOnlyTheBoxTakesClicks() {
        // Arrange
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 317, height: 74))
        let buttons = [NSButton(), NSButton()]
        let bar = RowActionsBar(buttons: buttons, fill: .black, ring: .white)
        bar.frame = RowActionsBarMetrics.frame(around: RowActionsBarMetrics.box(buttons: 2, inRow: host.bounds))
        host.addSubview(bar)
        bar.layoutSubtreeIfNeeded()

        // Act
        let onButton = host.hitTest(bar.convert(NSPoint(x: 24, y: 24), to: host))
        let onPadding = host.hitTest(bar.convert(NSPoint(x: 6, y: 24), to: host))
        let inReach = host.hitTest(bar.convert(NSPoint(x: 2, y: 24), to: host))

        // Assert
        #expect(buttons.map(\.frame) == [NSRect(x: 8, y: 8, width: 32, height: 32), NSRect(x: 40, y: 8, width: 32, height: 32)])
        #expect(onButton === buttons[0] && onPadding === bar && inReach === host)
    }

    /// The box is filled to its edge and the ring lies outside it, the reach beyond clear.
    @Test func ringLiesOutsideTheFilledBox() throws {
        // Arrange
        let bar = RowActionsBar(buttons: [NSView()], fill: .black, ring: .white)
        bar.frame = RowActionsBarMetrics.frame(around: RowActionsBarMetrics.box(buttons: 1, inRow: NSRect(x: 0, y: 0, width: 317, height: 74)))
        let bitmap = try #require(bar.bitmapImageRepForCachingDisplay(in: bar.bounds))
        let scale = CGFloat(bitmap.pixelsWide) / bar.bounds.width

        // Act
        bar.cacheDisplay(in: bar.bounds, to: bitmap)
        let colour = { (x: CGFloat, y: CGFloat) in bitmap.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB) }
        let fill = colour(6, 24)
        let ring = colour(3, 24)
        let beyond = colour(1, 24)

        // Assert
        #expect((fill?.brightnessComponent ?? 1) < 0.02 && (fill?.alphaComponent ?? 0) > 0.98)
        #expect((ring?.brightnessComponent ?? 0) > 0.98 && (ring?.alphaComponent ?? 0) > 0.98)
        #expect((beyond?.alphaComponent ?? 1) < 0.05)
    }
}
