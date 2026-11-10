package import AppKit

/// A page over the field's whole content, as the sign-in covers the main window (DESIGN.md 3.22). While it is up, the
/// field's other views wait in one hidden holder under the page, so nothing draws over or beside the page and neither
/// VoiceOver nor the key-view loop reaches what it hides. A view added to the field while the page is up (the docked
/// call bar, search's suggestions, the space column) joins them as it arrives, so it never draws over the page; one
/// placed above or below a waiting view (the space column above the rail) takes that place among them, so it is back
/// there when the page goes.
///
/// The cover never sets a covered view's own `isHidden`: the holder is what is hidden, so whatever a view's owner does
/// with the view meanwhile (search closing its suggestions, a call's bar leaving) is what the view shows once the page
/// goes and the views go back into the field in their order. The holder is flipped and spans the field, so a view's
/// frame means the same in it as in the field.
///
/// ```swift
/// let cover = FieldCover(field: shell.field)
/// cover.cover(with: page)        // the rail, the split view and anything added later wait under the page
/// shell.field.addSubview(page)
/// cover.uncover()                // back in the field, each as its owner left it
/// ```
@MainActor
package final class FieldCover {
    /// The field whose views the page covers.
    private weak var field: FieldView?
    /// The page, while it is up.
    package private(set) var page: NSView?
    /// The hidden view the covered views wait in, while the page is up.
    package private(set) var holder: NSView?

    /// A cover for `field`, which tells it of every view added to it.
    package init(field: FieldView) {
        self.field = field
        field.cover = self
    }

    /// Puts `page` up: every other view of the field moves into the hidden holder until `uncover()`. The caller adds the
    /// page to the field.
    package func cover(with page: NSView) {
        uncover()
        guard let field else {
            return
        }
        let holder = CoverHolder(frame: field.bounds)
        holder.autoresizingMask = [.width, .height]
        holder.isHidden = true
        let covered = field.subviews.filter { $0 !== page }
        self.page = page
        self.holder = holder
        field.addSubview(holder, positioned: .below, relativeTo: nil)
        for view in covered {
            holder.addSubview(view)
        }
    }

    /// Takes the cover down: the waiting views go back into the field in their order, where the holder was, each as its
    /// owner left it. The caller removes the page.
    package func uncover() {
        page = nil
        guard let holder else {
            return
        }
        self.holder = nil
        for view in holder.subviews {
            field?.addSubview(view, positioned: .below, relativeTo: holder)
        }
        holder.removeFromSuperview()
    }

    /// Places `view` among the waiting views `place` of `other`, or at their top or bottom when `other` is nil, while the
    /// page is up; false when the field adds it itself: no page is up, or `view` is the page or the holder.
    func place(_ view: NSView, _ place: NSWindow.OrderingMode, relativeTo other: NSView?) -> Bool {
        guard let holder, view !== page, view !== holder else {
            return false
        }
        if let other, !holder.subviews.contains(where: { $0 === other }) {
            holder.addSubview(view)
        } else {
            holder.addSubview(view, positioned: place, relativeTo: other)
        }
        return true
    }

    /// A view was added to the field: while the page is up, it waits under it with the others.
    func added(_ view: NSView) {
        guard let holder, view !== page, view !== holder else {
            return
        }
        holder.addSubview(view)
    }
}

/// The hidden view covered views wait in: flipped as the field is.
private final class CoverHolder: NSView {
    /// Flipped as the field is, so frames keep their meaning.
    override var isFlipped: Bool {
        true
    }
}
