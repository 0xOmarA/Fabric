package import AppKit

/// The sign-in status line, input or weather notice, and callout (DESIGN 3.22.2).
@MainActor
package enum SetupNoticeLayout {
    /// The 12 pt spinner's gap before its sentence.
    private static let statusGap: CGFloat = 6
    /// Where the triangle starts relative to the field.
    private static let glyphInk: CGFloat = 1.5
    /// Where the notice's sentence starts relative to the field.
    private static let textInk: CGFloat = 17
    /// The clearance before and between weather actions.
    private static let actionGap: CGFloat = 8
    /// Clearance between wrapped rows of actions.
    private static let actionRowGap: CGFloat = 4
    /// Space between actions in the callout.
    private static let calloutActionGap: CGFloat = 16

    /// Fits a waiting or finished sentence and its optional spinner, keeping the spinner decorative.
    package static func status(_ label: SetupFormLabel, spinner: NSView?, side: CGFloat, lineHeight: CGFloat, width: CGFloat, centred: Bool) -> SetupRow {
        let indent = spinner == nil ? 0 : side + statusGap
        let textWidth = max(0, width - indent)
        let height = max(lineHeight, label.height(forColumnWidth: textWidth))
        let lineWidth = min(textWidth, label.unwrappedWidth)
        return SetupRow(kind: .notice, height: height, views: (spinner.map { [$0] } ?? []) + [label]) { frame in
            let x = centred ? (frame.midX - (indent + lineWidth) / 2).rounded() : frame.minX
            spinner?.frame = CGRect(x: x, y: frame.minY + ((lineHeight - side) / 2).rounded(), width: side, height: side)
            label.frame = CGRect(x: x + indent, y: frame.minY, width: centred ? lineWidth : textWidth, height: height)
        }
    }

    /// Fits the inline triangle, its sentence and the available remediation links.
    package static func warning(
        _ label: SetupFormLabel, ink: NSColor, lineHeight: CGFloat, font: NSFont, width: CGFloat, actions: [NSButton]
    ) -> SetupRow {
        let image = RefusalTriangle.image()
        let glyph = NSImageView()
        glyph.image = image
        glyph.contentTintColor = ink
        glyph.imageScaling = .scaleNone
        let labelX = textInk - label.inkInset
        let textWidth = max(0, width - labelX)
        let textHeight = max(lineHeight, label.height(forColumnWidth: textWidth))
        let origins = buttonOrigins(actions, from: labelX, to: width, gap: actionGap, rowGap: actionRowGap)
        let height = textHeight + (actions.isEmpty ? 0 : actionGap + origins.height)
        let baseline = baseline(of: font, lineHeight: lineHeight)
        let mark = image.size
        return SetupRow(kind: .fieldLine, height: height, views: [glyph, label] + actions) { frame in
            glyph.frame = CGRect(x: frame.minX + glyphInk, y: (frame.minY + baseline - mark.height).rounded(), width: mark.width, height: mark.height)
            label.frame = CGRect(x: frame.minX + labelX, y: frame.minY, width: textWidth, height: textHeight)
            for (button, origin) in zip(actions, origins.points) {
                button.frame.origin = CGPoint(x: frame.minX + origin.x, y: frame.minY + textHeight + actionGap + origin.y)
            }
        }
    }

    /// Fits a field-attached callout and keeps its sentence and links in reading order.
    package static func callout(
        _ label: SetupFormLabel, actions: [NSButton], width: CGFloat, lineHeight: CGFloat, fill: @escaping (NSAppearance) -> NSColor
    ) -> SetupRow {
        let plate = SetupCalloutPlate(fill: fill)
        plate.addSubview(label)
        actions.forEach(plate.addSubview)
        let inset = SetupCalloutPlate.textInset
        let top = SetupPageMetrics.calloutPointerHeight + SetupCalloutPlate.topPadding
        let textWidth = max(0, width - 2 * inset + 2 * label.inkInset)
        let textHeight = max(lineHeight, label.height(forColumnWidth: textWidth))
        let origins = buttonOrigins(actions, from: inset, to: width - inset, gap: calloutActionGap, rowGap: 0)
        let linksHeight = actions.isEmpty ? 0 : max(lineHeight, origins.height)
        let height = top + textHeight + linksHeight + SetupCalloutPlate.bottomPadding
        return SetupRow(kind: .callout, height: height, views: [plate]) { frame in
            plate.frame = frame
            label.frame = CGRect(x: inset - label.inkInset, y: top, width: textWidth, height: textHeight)
            for (button, origin) in zip(actions, origins.points) {
                let titleDrop = ((lineHeight - button.frame.height) / 2).rounded() + SetupCalloutPlate.linkDrop
                button.frame.origin = CGPoint(x: origin.x, y: top + textHeight + origin.y + titleDrop)
            }
        }
    }

    /// The native line's first baseline under its top.
    package static func baseline(of font: NSFont, lineHeight: CGFloat) -> CGFloat {
        lineHeight + font.descender
    }

    /// Places the action controls in reading order, with overflow on the next line.
    private static func buttonOrigins(
        _ buttons: [NSButton], from start: CGFloat, to end: CGFloat, gap: CGFloat, rowGap: CGFloat
    ) -> (points: [CGPoint], height: CGFloat) {
        var points: [CGPoint] = []
        var x = start
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for button in buttons {
            let size = button.frame.size
            if x > start, x + size.width > end {
                x = start
                y += rowHeight + rowGap
                rowHeight = 0
            }
            points.append(CGPoint(x: x, y: y))
            x += size.width + gap
            rowHeight = max(rowHeight, size.height)
        }
        return (points, buttons.isEmpty ? 0 : y + rowHeight)
    }
}

/// The callout's plate (DESIGN 3.22.2), Slack's yellow note (gallery `02-desktop-onboarding/01`, measured at the capture's
/// scale): `signInNoteFill`, radius 4, with a 20 pt wide, 10 pt tall pointer on its top edge 36 pt in from its leading
/// edge, pointing up at the field it concerns. The view is the plate with the pointer's 10 pt above it.
package final class SetupCalloutPlate: NSView {
    /// The pointer's height above the plate.
    static let pointerHeight = SetupPageMetrics.calloutPointerHeight
    /// The pointer's width at its base.
    static let pointerWidth: CGFloat = 20
    /// The pointer's centre from the plate's leading edge.
    static let pointerCentre: CGFloat = 36
    /// The plate's corner radius.
    static let radius: CGFloat = 4
    /// Where the sentence's and the links' glyphs start inside the plate: Slack's 27.5 px at the replica's 2.18 px per pt.
    static let textInset: CGFloat = 12
    /// The space between the plate's top and the sentence's line, so its capitals start 14.7 pt down as Slack's.
    static let topPadding: CGFloat = 7
    /// The space between the links' line and the plate's bottom, so the plate ends 24.5 pt under the links' capitals.
    static let bottomPadding: CGFloat = 10.5
    /// How much lower than centred a link's 18 pt frame sits on its 22 pt line, so the links' lines are 22.25 pt apart
    /// from the sentence's as Slack's are.
    static let linkDrop: CGFloat = 2.5
    /// The fill in the current appearance.
    private let fill: (NSAppearance) -> NSColor

    /// A plate in the fill `contrast` resolves.
    init(fill: @escaping (NSAppearance) -> NSColor) {
        self.fill = fill
        super.init(frame: .zero)
    }

    /// Plates are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-down coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// The plate's rectangle, under the pointer.
    package var plateRect: CGRect {
        CGRect(x: 0, y: Self.pointerHeight, width: bounds.width, height: max(0, bounds.height - Self.pointerHeight))
    }

    /// The pointer's tip.
    package var pointerTip: CGPoint {
        CGPoint(x: Self.pointerCentre, y: 0)
    }

    /// The fill now.
    package var fillColour: NSColor {
        fill(effectiveAppearance)
    }

    /// Draws the plate and its pointer.
    override package func draw(_ dirtyRect: NSRect) {
        fillColour.setFill()
        NSBezierPath(roundedRect: plateRect, xRadius: Self.radius, yRadius: Self.radius).fill()
        let pointer = NSBezierPath()
        pointer.move(to: CGPoint(x: Self.pointerCentre - Self.pointerWidth / 2, y: Self.pointerHeight + 0.5))
        pointer.line(to: pointerTip)
        pointer.line(to: CGPoint(x: Self.pointerCentre + Self.pointerWidth / 2, y: Self.pointerHeight + 0.5))
        pointer.close()
        pointer.fill()
    }

    /// Redraws in the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

