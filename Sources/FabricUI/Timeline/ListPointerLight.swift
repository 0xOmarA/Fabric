package import AppKit

/// A clickable part of a list row that shows a hover look of its own (a sender's name underlined, a link card's Hide
/// Preview, the replies bar's fill, the intro's profile button): its look is a function of where the pointer is now.
/// `pointerIsAt(nil)` drops it; `pointerIsAt(point)` (window coordinates) shows it only where the point lies in the part
/// and a click there would reach it.
@MainActor
package protocol PointerFollowing: NSView {
    /// The pointer is at `point`, or over none of the part: the look follows. `hit` is the window's hit at `point`
    /// when the caller already has it, so the part runs no hit test of its own.
    func pointerIsAt(_ point: CGPoint?, hit: WindowHit?)
}

extension PointerFollowing {
    /// Growing the composer can slide a control under the pointer. Let the
    /// next movement light it. A click still goes straight to the control.
    func receivesHover(at point: CGPoint?, given hit: WindowHit? = nil) -> Bool {
        guard let point, bounds.contains(convert(point, from: nil)),
            (FormKit.window(of: self) as? ShellWindow)?.pointerIsParked(at: point) != true else { return false }
        return receivesClick(at: point, given: hit)
    }
}

/// The one hover look of the window's lists (the owner's report of 2026-11-16: a sender name kept its underline after a
/// scroll carried it away from a still pointer, until nine names were underlined at once). At most one part is lit at a
/// time, and it is the one under the pointer now:
///
/// - a part that lights dims whichever part was lit before, so an enter AppKit sends for the next row never leaves
///   the last one lit, even when its exit never comes (a row scrolled off and reused, a view taken out of the window);
/// - after any scroll or change of rows, however made (wheel, momentum, keys, a jump, rows arriving), the list calls
///   `rested(at:in:parts:)` with where the pointer is and the parts of the row there: the part lit before dims when
///   the pointer no longer lies on it, and the part it lies on decides from one window hit test, run only then.
///
/// Message text links keep their own one-lit rule (`MessageTextView.pointerRested`), which the same pass calls; the
/// sidebar, search results, Files and the directory decide their hover from one `HoverTracker` per list.
///
/// ```swift
/// ListPointerLight.rested(at: pointer, in: scrollView) { point in rowParts(at: point) }
/// ```
@MainActor
package enum ListPointerLight {
    /// The part lit now, if any.
    private static weak var litView: NSView?

    /// `part` joined a window (`true`) or left it: one taken out (its row scrolled off and set aside for reuse) gets no
    /// exit from AppKit, so its look goes now.
    package static func part(_ part: any PointerFollowing, isShown shown: Bool) {
        if !shown {
            part.pointerIsAt(nil, hit: nil)
        }
    }

    /// The part lit now.
    package static var lit: (any PointerFollowing)? {
        litView as? any PointerFollowing
    }

    /// `part` lit its look: the part lit before drops its own.
    package static func didLight(_ part: any PointerFollowing) {
        if let other = lit, other !== part {
            other.pointerIsAt(nil, hit: nil)
        }
        litView = part
    }

    /// `part` dropped its look.
    package static func didDim(_ part: any PointerFollowing) {
        if litView === part {
            litView = nil
        }
    }

    /// The rows of `container` moved under a pointer that may not have: `point` is where the pointer is (window
    /// coordinates; nil when it is off the window or the window is not key), and `parts` gives the parts of the row at
    /// a point, found by position (no other row is looked at). The part lit before dims when the point no longer lies
    /// on it; the part the point lies on decides its look from one window hit test, which runs only then: a scroll
    /// frame with the pointer over no part's place costs none, as the hover's budget asks (`HoverCostTests`).
    package static func rested(at point: CGPoint?, in container: NSView, parts: (CGPoint) -> [any PointerFollowing]) {
        guard let point else {
            lit?.pointerIsAt(nil, hit: nil)
            return
        }
        let over = parts(point).first { lies(point, on: $0) }
        if let lit, lit !== over, !lies(point, on: lit) {
            lit.pointerIsAt(nil, hit: nil)
        }
        guard let over else {
            return
        }
        over.pointerIsAt(point, hit: container.windowHit(at: point))
    }

    /// Whether `point` (window coordinates) lies on `part` where it shows, by position alone.
    private static func lies(_ point: CGPoint, on part: any PointerFollowing) -> Bool {
        !part.isHiddenOrHasHiddenAncestor && part.bounds.contains(part.convert(point, from: nil))
    }
}
