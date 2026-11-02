package import AppKit

/// Paints the tinted push buttons of a render's critic pass (DESIGN.md 5.4, "A tinted control … is painted with its
/// bezel colour's role at the primary prominence").
///
/// An offscreen window is never key and its app never active, so AppKit draws every push button in the inactive style:
/// a `bezelColor` tint, such as the full page's one `primaryGreen` button [D44], draws as a grey untinted bezel, and
/// the critic could not see the page's one green action. The plain pass keeps what AppKit drew (the pixel audits read
/// it); the critic pass paints each tinted push button's bezel over it, as the active window draws it: the bezel's
/// shape (a capsule at the button's alignment rectangle) filled with the role's resolved colour, and the title centred
/// on it in `onPrimary` (white), the title colour of a filled button. The colour is the one the sidecar records as
/// `bezel`.
///
/// ```swift
/// let bezels = OffscreenTints.bezels(in: sheetView)
/// let critic = try OffscreenTints.criticPass(of: plain, painting: bezels)
/// ```
@MainActor
package enum OffscreenTints {
    /// The tinted push buttons under `root`, each framed in `root`'s coordinates (`root` is flipped: y down), skipping
    /// hidden ones.
    package static func bezels(in root: NSView) -> [TintedBezel] {
        var found: [TintedBezel] = []
        var pending: [NSView] = [root]
        while let view = pending.popLast() {
            pending.append(contentsOf: view.subviews)
            guard let button = view as? TintedPushButton, !button.isHiddenOrHasHiddenAncestor else {
                continue
            }
            let frame = button.convert(bezelRect(of: button), to: root)
            let appearance = DesignAppearance(button.effectiveAppearance)
            found.append(
                TintedBezel(
                    frame: frame, colour: FabricColor.resolved(button.bezelRole, in: appearance), ink: FabricColor.resolved(.onPrimary, in: appearance), title: button.title,
                    font: button.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize(for: button.controlSize))))
        }
        return found
    }

    /// The visible bezel of `button` in its own coordinates: its bounds less its alignment insets, the part a push button
    /// draws (the rest is room for its shadow and focus ring).
    private static func bezelRect(of button: NSButton) -> CGRect {
        let insets = button.alignmentRectInsets
        let bounds = button.bounds
        return CGRect(
            x: insets.left, y: button.isFlipped ? insets.top : insets.bottom, width: max(0, bounds.width - insets.left - insets.right),
            height: max(0, bounds.height - insets.top - insets.bottom))
    }

    /// `plain` with `bezels` painted over it, as a new bitmap of the same pixel size and point size; `plain` itself is
    /// left as AppKit drew it. With no bezels, `plain` is returned as it is.
    package static func criticPass(of plain: NSBitmapImageRep, painting bezels: [TintedBezel]) throws(GalleryRenderError) -> NSBitmapImageRep {
        guard !bezels.isEmpty else {
            return plain
        }
        let rep = try GalleryRenderer.blankBitmap(size: plain.size)
        guard let bitmapContext = NSGraphicsContext(bitmapImageRep: rep) else {
            throw .bitmap
        }
        let context = bitmapContext.cgContext
        let wanted = CGFloat(rep.pixelsWide) / max(1, rep.size.width)
        let current = context.userSpaceToDeviceSpaceTransform.a
        if current > 0, abs(current - wanted) > 0.001 {
            context.scaleBy(x: wanted / current, y: wanted / current)
        }
        let previous = NSGraphicsContext.current
        defer { NSGraphicsContext.current = previous }
        NSGraphicsContext.current = bitmapContext
        plain.draw(in: CGRect(origin: .zero, size: plain.size), from: .zero, operation: .copy, fraction: 1, respectFlipped: false, hints: nil)
        context.translateBy(x: 0, y: plain.size.height)
        context.scaleBy(x: 1, y: -1)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        for bezel in bezels {
            bezel.paint()
        }
        context.flush()
        return rep
    }
}

/// One tinted push button as the critic pass paints it: its bezel's frame in the sheet (y down), the resolved bezel
/// colour, and its title with its ink and font.
@MainActor
package struct TintedBezel {
    /// The bezel's frame in the sheet, y down.
    package let frame: CGRect
    /// The bezel colour, resolved in the button's appearance.
    package let colour: SRGBValue
    /// The title's ink: `onPrimary`.
    package let ink: SRGBValue
    /// The title.
    package let title: String
    /// The title's font.
    package let font: NSFont

    /// A bezel at `frame` in `colour`, titled `title` in `ink` and `font`.
    package init(frame: CGRect, colour: SRGBValue, ink: SRGBValue, title: String, font: NSFont) {
        self.frame = frame
        self.colour = colour
        self.ink = ink
        self.title = title
        self.font = font
    }

    /// Fills the bezel's capsule with the colour and draws the title centred on it in its ink, in the current (flipped)
    /// graphics context.
    func paint() {
        colour.color.setFill()
        let radius = frame.height / 2
        NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius).fill()
        let title = NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: ink.color])
        let size = title.size()
        title.draw(at: CGPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2))
    }
}
