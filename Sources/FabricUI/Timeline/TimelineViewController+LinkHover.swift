internal import AppKit

/// The underline of the link under the pointer when the rows move under a pointer that may not have (C41): a scroll, the
/// list following new messages, rows reloaded. The pointer's own moves reach each message's text directly; this is the
/// one place that decides again without a move, from where the pointer is, so after a scroll the link now under the
/// pointer is the one underlined and the one that was is not.
extension TimelineViewController {
    /// The message text under the pointer decides its underline again, and a link lit elsewhere in the transcript goes.
    /// No row is walked and nothing is laid out: one row lookup by position, and a window hit test only when the
    /// pointer is on a link, or on a part with a hover look of its own.
    func followLinkUnderPointer() {
        let point = scrollHoverRest == nil ? linkPointer() : nil
        MessageTextView.pointerRested(at: point, over: point.flatMap(messageText(under:)), in: scrollView)
        // Every other hover look in the rows (a sender's name, a link card, the intro's button) follows the same
        // pointer: the part under it, among the parts of the one row there, lights, and the one lit before dims. The
        // replies bars are the scroll's own pass's (`pointerRested()`), which re-aims them already.
        ListPointerLight.rested(at: point, in: scrollView) { [weak self] point in
            self?.shownRow(under: point)?.pointerParts.filter { !($0 is RepliesBarView) } ?? []
        }
    }

    /// Where the pointer is, in window coordinates: a test's source, else the key window's pointer; nil while the window
    /// is not key, where no link is underlined.
    private func linkPointer() -> CGPoint? {
        if let pointerSource {
            return pointerSource()
        }
        guard let window = FormKit.window(of: view), window.isKeyWindow else {
            return nil
        }
        return window.mouseLocationOutsideOfEventStream
    }

    /// The message text of the loaded row under `point` (window coordinates), if any.
    private func messageText(under point: CGPoint) -> MessageTextView? {
        shownRow(under: point)?.textView
    }

    /// The loaded row view under `point` (window coordinates) in the shown part of the list, if any.
    private func shownRow(under point: CGPoint) -> TimelineRowView? {
        let clip = scrollView.contentView
        guard clip.bounds.contains(clip.convert(point, from: nil)) else {
            return nil
        }
        let index = table.row(at: table.convert(point, from: nil))
        guard index >= 0 else {
            return nil
        }
        return table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView
    }
}
