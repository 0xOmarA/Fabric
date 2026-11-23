package import AppKit

/// The C62 banner's inset and the settled unread landing's ink-free top band.
nonisolated package enum UnreadBannerClearance {
    /// The edges alongside the native 28 pt glass strip.
    private static let sideInset: CGFloat = 16
    /// Space from the glass's lower edge to the New line.
    private static let markerGap: CGFloat = 8

    /// Places the bar below the header in the viewport's coordinate direction.
    package static func frame(in viewport: CGRect, height: CGFloat, gap: CGFloat, flipped: Bool) -> CGRect {
        let y = flipped ? viewport.minY + gap : viewport.maxY - gap - height
        return CGRect(x: viewport.minX + sideInset, y: y, width: max(viewport.width - 2 * sideInset, 0), height: height)
    }

    /// The New line rests here when opening or jumping to the first unread message.
    package static func markerOffset(height: CGFloat, gap: CGFloat) -> CGFloat {
        height + gap + markerGap
    }

    /// The band of preceding rows to cover at the settled landing, including a landing limited by the live end.
    package static func coveredBand(in viewport: CGRect, markerTop: CGFloat, height: CGFloat, gap: CGFloat, atLiveEnd: Bool) -> CGRect? {
        let offset = markerTop - viewport.minY
        let rest = markerOffset(height: height, gap: gap)
        guard abs(offset - rest) <= 0.5 || atLiveEnd && offset >= rest else { return nil }
        return CGRect(x: viewport.minX, y: viewport.minY, width: viewport.width, height: min(rest, offset, viewport.height))
    }

    /// The viewport prefix covered through the last intersecting row.
    package static func coverFrame(in viewport: CGRect, height: CGFloat, flipped: Bool) -> CGRect {
        let height = min(max(height, 0), viewport.height)
        return CGRect(
            x: viewport.minX, y: flipped ? viewport.minY : viewport.maxY - height,
            width: viewport.width, height: height)
    }
}

/// A passive backdrop below the glass that masks preceding rows without changing their own drawing.
@MainActor
package final class UnreadBannerCoverView: NSView {
    /// The transcript card's surface in the host's appearance.
    private let fill: NSColor
    /// A part of the cover left unpainted, in the cover's own coordinates: the New line's label, which overhangs its
    /// one-point row upwards into the covered band and must show whole (null for none).
    package var notch: CGRect = .null {
        didSet {
            if notch != oldValue { needsDisplay = true }
        }
    }

    /// The backdrop uses the same surface colour as the transcript's host.
    package init(fill: NSColor) {
        self.fill = fill
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = true
        setAccessibilityElement(false)
    }

    /// The cover is never decoded from an archive.
    package required init?(coder: NSCoder) { nil }

    /// Keeps this flat portion of the transcript clear of backing ink.
    package override func draw(_ dirtyRect: NSRect) {
        fill.setFill()
        let painted = NSBezierPath(rect: bounds.intersection(dirtyRect))
        let hole = notch.intersection(bounds)
        if !hole.isEmpty {
            painted.append(NSBezierPath(rect: hole))
            painted.windingRule = .evenOdd
        }
        painted.fill()
    }

    /// The backdrop never captures input belonging to the scroll view.
    package override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
