package import AppKit

/// A view shown in a list's place that paints its own surface (the Mentions and Unreads panes' neutral field): the
/// list's host continues that surface under the notices at the pane's foot, so they sit on the pane they belong to.
@MainActor
package protocol ListSurfacePainting: NSView {
    /// The surface's colour.
    var surfaceFill: NSColor { get }
}

/// Fills a list viewport with either its current content or a state occupying the same bounds.
///
/// The list pane's foot notices [C36] lie over the pane's foot with no backdrop of their own; `footInset` is their
/// height. A view in the content's place ends above them, so none of its rows draws or takes a click under them and its
/// last row scrolls into view above them, and its surface (`ListSurfacePainting`) is continued below it, under the
/// notices. The content frames itself against the same height (the room list's `footerHeight`), since its header,
/// rules and section pairs depend on it.
package final class ListContentHost: ProgrammaticView {
    /// The native sidebar's proposal before the split view has provided a size.
    nonisolated package static let sidebarSize = CGSize(width: 260, height: 600)
    /// The content view stays mounted while a replacement is shown.
    private let content: NSView
    /// The current state or alternate list.
    private var replacement: NSView?
    /// The horizontal space around the active alternate content.
    private var sideInset: CGFloat = 0
    /// The replacement's surface under the foot notices, while a replacement that paints one shows above a foot.
    private var footBand: ActivityCardField?
    /// The height of the notices over the host's foot, 0 with none: the replacement ends above it.
    package var footInset: CGFloat = 0 {
        didSet {
            if footInset != oldValue {
                placeReplacement()
            }
        }
    }

    /// A viewport for one list and its alternate content.
    package init(content: NSView, size: CGSize = .zero) {
        self.content = content
        super.init(frame: CGRect(origin: .zero, size: size))
        addSubview(content)
        content.frame = bounds
    }

    /// Retains the original list's selection and scroll position while a different view is visible.
    package func show(_ replacement: NSView?, sideInset: CGFloat = 0) {
        guard self.replacement !== replacement || self.sideInset != sideInset else { return }
        self.sideInset = sideInset
        self.replacement?.removeFromSuperview()
        footBand?.removeFromSuperview()
        footBand = (replacement as? any ListSurfacePainting).map { ActivityCardField(fill: $0.surfaceFill) }
        self.replacement = replacement
        if let replacement {
            footBand.map { addSubview($0) }
            addSubview(replacement)
        }
        placeReplacement()
        content.isHidden = replacement != nil
        needsLayout = true
    }

    /// Keep the table in the key loop while swapping the entire visual surface,
    /// including the field under the foot notices, in a single frame.
    package func displayReplacement(_ visible: Bool) {
        guard let replacement else { return }
        content.isHidden = visible
        replacement.alphaValue = visible ? 1 : 0
        footBand?.alphaValue = replacement.alphaValue
    }

    /// The part of the bounds above the foot notices.
    private var aboveFoot: CGRect {
        let inset = min(max(footInset, 0), bounds.height)
        return CGRect(x: bounds.minX, y: bounds.minY + inset, width: bounds.width, height: bounds.height - inset)
    }

    /// The alternate body keeps its horizontal padding when the pane resizes and ends above the foot notices.
    private var replacementFrame: CGRect {
        aboveFoot.insetBy(dx: min(sideInset, bounds.width / 2), dy: 0)
    }

    /// Frames the replacement above the foot and its surface's band below it.
    private func placeReplacement() {
        replacement?.frame = replacementFrame
        let band = CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: aboveFoot.minY - bounds.minY)
        footBand?.frame = band
        footBand?.isHidden = band.height <= 0
    }

    /// The content fills the bounds; the replacement ends above the foot notices.
    package override func layout() {
        super.layout()
        content.frame = bounds
        placeReplacement()
    }
}
