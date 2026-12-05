package import AppKit

/// The resolved drawing values for a reply summary (DESIGN C53 and C54).
package struct ReplySummaryInk {
    /// The count, including its font and ink.
    package let count: NSAttributedString
    /// The last reply, including its font and ink.
    package let last: NSAttributedString
    /// The hover action's words.
    package let cue: NSAttributedString
    /// Its tinted chevron.
    package let chevron: NSImage?
    /// The hover outline's 1 pt edge, drawn over the fill, and the divider's rule.
    package let edge: NSColor
    /// The fill behind the bar on hover.
    package let background: NSColor
    /// The dot for an unread reply or mention, as appropriate.
    package let dot: NSColor
    /// Whether the last reply shows at rest too, or only while the bar is hovered.
    package let lastAtRest: Bool

    /// Shapes the caller's localized labels with the same ink used to measure and draw their three lanes.
    package init(
        labels: (count: String, last: String, cue: String), type: (count: NSFont, last: NSFont, cue: NSFont),
        countColour: NSColor, secondary: NSColor, chevron: NSImage?, edge: NSColor, background: NSColor, dot: NSColor,
        rightToLeft: Bool = false, lastAtRest: Bool = true
    ) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.alignment = rightToLeft ? .right : .left
        count = NSAttributedString(string: labels.count, attributes: [.font: type.count, .foregroundColor: countColour])
        last = NSAttributedString(string: labels.last, attributes: [.font: type.last, .foregroundColor: secondary, .paragraphStyle: paragraph])
        cue = NSAttributedString(string: labels.cue, attributes: [.font: type.cue, .foregroundColor: secondary, .paragraphStyle: paragraph])
        self.chevron = chevron
        self.edge = edge
        self.background = background
        self.dot = dot
        self.lastAtRest = lastAtRest
    }
}

/// Paints the measured reply summary. The host supplies the face views and any action.
private enum ReplySummaryFace {
    /// The outer radius of the bar's hover outline (DESIGN C53).
    private static let hoverRadius: CGFloat = 6
    /// The width of the hover outline's edge: Slack's 1 pt border.
    private static let hoverEdge: CGFloat = 1

    /// Draws from the layout that positions the repliers and the button. Hovered, the fill covers the whole box and the
    /// edge lies over it, as Slack's border lies over its bar's background.
    static func draw(_ layout: ReplySummaryLayout, ink: ReplySummaryInk, hovered: Bool) {
        if hovered, let hover = layout.hover {
            ink.background.setFill()
            NSBezierPath(roundedRect: hover, xRadius: hoverRadius, yRadius: hoverRadius).fill()
            let half = hoverEdge / 2
            let edge = NSBezierPath(roundedRect: hover.insetBy(dx: half, dy: half), xRadius: hoverRadius - half, yRadius: hoverRadius - half)
            edge.lineWidth = hoverEdge
            ink.edge.setStroke()
            edge.stroke()
        }
        if let dot = layout.dot {
            ink.dot.setFill()
            NSBezierPath(ovalIn: dot).fill()
        }
        ink.count.draw(at: layout.count.origin)
        if hovered {
            if let last = layout.lastReplyOnHover {
                ink.last.draw(with: last, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
            }
        } else if ink.lastAtRest, let last = layout.lastReply {
            ink.last.draw(at: last.origin)
        }
        if let rule = layout.rule {
            ink.edge.setFill()
            rule.fill()
        }
        if hovered {
            if let cue = layout.cue {
                ink.cue.draw(with: cue, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
            }
            if let chevron = layout.chevron {
                ink.chevron?.draw(in: chevron)
            }
        }
    }
}

/// Draws the reply summary and its hover overhang in the host's row coordinates (DESIGN C53 and C54).
package final class ReplySummaryView: NSView {
    /// Resolves the current appearance's words and ink from the host.
    private let ink: (NSView?) -> ReplySummaryInk?
    /// The geometry shared by the drawing and the host's portrait placement.
    private var measured: ReplySummaryLayout?
    /// The view that supplies the reply summary's appearance.
    package weak var appearanceHost: NSView?
    /// Whether the host can take a click at the pointer.
    package var hovered = false {
        didSet {
            if hovered != oldValue {
                needsDisplay = true
            }
        }
    }

    /// Creates a passive reply summary, passing its appearance host to the callback.
    package init(ink: @escaping (NSView?) -> ReplySummaryInk?) {
        self.ink = ink
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    /// Constructed in code by its caller.
    package required init?(coder: NSCoder) { nil }

    /// Uses the measured geometry without taking a click or naming an extra AX element.
    package func show(_ layout: ReplySummaryLayout) {
        measured = layout
        needsDisplay = true
    }

    /// The measured parts are in top-down row coordinates.
    package override var isFlipped: Bool { true }

    /// The host owns the whole reply button, including its input and accessible action.
    package override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Paints the held layout with the current appearance's colours.
    package override func draw(_ dirtyRect: NSRect) {
        let host = appearanceHost
        guard let measured, let ink = ink(host) else { return }
        ReplySummaryFace.draw(measured, ink: ink, hovered: hovered)
    }
}
