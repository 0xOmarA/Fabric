package import AppKit
package import FabricComponents

/// The window's key-view loop in DESIGN.md 3.32.5's order: one chain of `nextKeyView` links through every stop the
/// window draws, region after region, that comes back to where it started.
///
/// The caller names the regions in their order, each as a list of parts. A part contributes the stops under it in
/// reading order (rows from the top, each row from the leading edge: the left, or the right in a right-to-left window),
/// except the stops under a later or nested part, which that part contributes; so the conversation card's part, then
/// its composer's text view, then the composer's box put the card's header, tabs and transcript first, then the text
/// view, then the box's buttons. The toolbar's items come first and every stop no region names (a banner along the
/// window's foot, the docked call bar) last, so no control the window draws is left out of the loop.
///
/// A stop is a control (a label aside: a text field that neither edits nor selects), a text view that edits or selects,
/// or another view that accepts first responder. A control's subviews belong to its stop (a search field's cancel
/// button, a table's rows), as do a `KeyViewLeaf`'s (a pinned message's card, whose row draws buttons the card takes
/// the clicks of); a hidden view and everything under it is passed over. The chain links every stop whether
/// it can take focus now or not: AppKit's `nextValidKeyView` passes over a button while Keyboard Navigation is off,
/// as it passes over a disabled control, so Tab and Full Keyboard Access follow the same chain.
///
/// ```swift
/// let stops = KeyViewLoop.stops(toolbar: [band], regions: [[rail], [list], [card, composer.textView, composerBox]], rest: content)
/// KeyViewLoop.link(stops, replacing: previous)
/// ```
package enum KeyViewLoop {
    /// The stops of the loop: those under `toolbar`'s views, then each region's in order, then the stops under `rest`
    /// that no part claimed, each part's in reading order. `rest` is also where reading order is measured, and its
    /// layout direction decides which edge a row starts from.
    package static func stops(toolbar: [NSView], regions: [[NSView]], rest: NSView) -> [NSView] {
        chain(toolbar: toolbar, regions: regions, rest: rest).stops
    }

    /// The loop's stops, as `stops(toolbar:regions:rest:)` orders them, with the scroll view each one's link enters
    /// through when it is a scroll view's document.
    package static func chain(toolbar: [NSView], regions: [[NSView]], rest: NSView) -> KeyViewChain {
        let rightToLeft = rest.userInterfaceLayoutDirection == .rightToLeft
        let parts = toolbar.map { [$0] } + regions + [[rest]]
        let roots = Set(parts.joined().map(ObjectIdentifier.init))
        var walk = StopWalk(roots: roots)
        var stops: [NSView] = []
        for part in parts.joined() where part === rest || part.isDescendant(of: rest) || toolbar.contains(where: { $0 === part }) {
            var found: [NSView] = []
            walk.collect(part, isRoot: true, into: &found)
            stops += readingOrder(found, rightToLeft: rightToLeft)
        }
        return KeyViewChain(stops: stops, entries: walk.entries)
    }

    /// Links `stops` into one closed loop, each stop's next key view the one after it and the last's the first, and
    /// clears the next key view of every view of `previous` that is no longer a stop, so no view the window stopped
    /// drawing still leads into the loop.
    package static func link(_ stops: [NSView], replacing previous: [NSView]) {
        link(KeyViewChain(stops: stops, entries: [:]), replacing: previous)
    }

    /// Links `chain` as `link(_:replacing:)` links its stops, except that the link into a scroll view's document (a
    /// table, a text view) goes to its scroll view: AppKit links a scroll view to its clip view and the clip view to the
    /// document itself, so the loop enters the document as AppKit's own loop does, ⇧Tab leaves it the same way, and the
    /// scroll view's own links stay as AppKit keeps them.
    package static func link(_ chain: KeyViewChain, replacing previous: [NSView]) {
        let stops = chain.stops
        let current = Set(stops.map(ObjectIdentifier.init))
        for view in previous where !current.contains(ObjectIdentifier(view)) {
            KeyViewLinkIsland.link(view, to: nil)
        }
        guard let first = stops.first else {
            return
        }
        for (view, next) in zip(stops, stops.dropFirst() + [first]) {
            let entry = chain.entries[ObjectIdentifier(next)] ?? next
            if KeyViewLinkIsland.next(of: view) !== entry {
                KeyViewLinkIsland.link(view, to: entry)
            }
        }
    }

    /// The view `view`'s next key view link leads to, as Tab and Full Keyboard Access read it before passing over the
    /// views that cannot take focus now.
    package static func next(after view: NSView) -> NSView? {
        KeyViewLinkIsland.next(of: view)
    }

    /// Whether `view` is a stop of the loop. A scroll view and its clip view are not: AppKit links them to the document
    /// they show, which is the stop.
    package static func isStop(_ view: NSView) -> Bool {
        if view is NSScrollView || view is NSClipView {
            return false
        }
        if let field = view as? NSTextField {
            return field.isEditable || field.isSelectable
        }
        // A picture is a control only to AppKit's class tree: one that cannot be edited takes no keyboard focus.
        if let image = view as? NSImageView {
            return image.isEditable
        }
        if view is NSControl {
            return true
        }
        if let text = view as? NSTextView {
            return text.isEditable || text.isSelectable
        }
        return view.acceptsFirstResponder
    }

    /// `views` in reading order: grouped into rows from the top of the window, a view joining the row before it when
    /// each one's middle lies within the other's height, and each row from its leading edge. A view is placed by the
    /// part of it its scroll views show, so a transcript taller than its card sits where it is seen; one scrolled out of
    /// sight is placed by its whole frame.
    package static func readingOrder(_ views: [NSView], rightToLeft: Bool) -> [NSView] {
        let placed = views.enumerated().map { index, view in PlacedStop(view: view, rect: Self.rect(of: view), index: index) }
        let sorted = placed.sorted { ($0.top, $0.index) < ($1.top, $1.index) }
        var rows: [[PlacedStop]] = []
        for stop in sorted {
            if let anchor = rows.last?.first, anchor.sharesARow(with: stop) {
                rows[rows.count - 1].append(stop)
            } else {
                rows.append([stop])
            }
        }
        return rows.flatMap { row in
            row.sorted { first, second in
                let (a, b) = rightToLeft ? (-first.rect.maxX, -second.rect.maxX) : (first.rect.minX, second.rect.minX)
                return (a, first.index) < (b, second.index)
            }
            .map(\.view)
        }
    }

    /// The rectangle `view` is placed by, in its window's coordinates (or its root view's, outside a window): the part of
    /// its bounds its ancestors show. A view that does not clip to its bounds reports a visible rectangle beyond them, so
    /// the bounds cut it.
    private static func rect(of view: NSView) -> CGRect {
        let visible = view.visibleRect.intersection(view.bounds)
        let local = visible.isEmpty ? view.bounds : visible
        return view.convert(local, to: nil)
    }
}

/// A stop with the rectangle reading order places it by.
private struct PlacedStop {
    /// The stop.
    let view: NSView
    /// Its rectangle in window coordinates, whose y grows upwards.
    let rect: CGRect
    /// Its place among the stops as collected, which breaks ties.
    let index: Int

    /// The distance of its top edge from the window's top: smaller is higher.
    var top: CGFloat {
        -rect.maxY
    }

    /// Whether `other` reads in the same row: each one's middle lies within the other's height.
    func sharesARow(with other: PlacedStop) -> Bool {
        let spans = (rect.minY...rect.maxY, other.rect.minY...other.rect.maxY)
        return spans.0.contains(other.rect.midY) && spans.1.contains(rect.midY)
    }
}

/// The stops of a key-view loop in order, with the scroll view a stop's incoming link goes to when the stop is a scroll
/// view's document.
package struct KeyViewChain {
    /// The stops, in the loop's order.
    package let stops: [NSView]
    /// The enclosing scroll view of each stop that is one's document, by the stop.
    let entries: [ObjectIdentifier: NSView]
}

/// One collection of a loop's stops: the part roots it does not enter, the stops taken so far, and the scroll views it
/// passed with the documents they show.
private struct StopWalk {
    /// The parts' roots, each collected on its own.
    let roots: Set<ObjectIdentifier>
    /// The stops some part already took.
    var taken: Set<ObjectIdentifier> = []
    /// Each scroll view passed, by its document view.
    var entries: [ObjectIdentifier: NSView] = [:]

    /// Adds the stops under `view` (itself first when it is one) that no part took yet to `found`, depth first in
    /// subview order: never under a hidden view, a control, or another part's root.
    mutating func collect(_ view: NSView, isRoot: Bool, into found: inout [NSView]) {
        guard !view.isHidden, isRoot || !roots.contains(ObjectIdentifier(view)) else {
            return
        }
        if let scroll = view as? NSScrollView, let document = scroll.documentView {
            entries[ObjectIdentifier(document)] = scroll
        }
        if KeyViewLoop.isStop(view), taken.insert(ObjectIdentifier(view)).inserted {
            found.append(view)
        }
        guard KeyboardFocusScopeView.includesChildren(of: view) else {
            return
        }
        for subview in view.subviews {
            collect(subview, isRoot: false, into: &found)
        }
    }
}

/// A view that is one stop of the key-view loop with everything under it, as a control is: the loop never enters it.
package class KeyViewLeaf: KeyboardFocusScopeView {}
