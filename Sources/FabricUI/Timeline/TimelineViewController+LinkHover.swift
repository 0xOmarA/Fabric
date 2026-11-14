internal import AppKit

/// The underline of the link under the pointer when the rows move under a pointer that may not have (C41): a scroll, the
/// list following new messages, rows reloaded. The pointer's own moves reach each message's text directly; this is the
/// one place that decides again without a move, from where the pointer is, so after a scroll the link now under the
/// pointer is the one underlined and the one that was is not.
extension TimelineViewController {
    /// The message text under the pointer decides its underline again, and a link lit elsewhere in the transcript goes.
    /// No row is walked and nothing is laid out: one row lookup by position, and a window hit test only when the pointer
    /// is on a link.
    func followLinkUnderPointer() {
        let point = linkPointer()
        MessageTextView.pointerRested(at: point, over: point.flatMap(messageText(under:)), in: scrollView)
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
        let clip = scrollView.contentView
        guard clip.bounds.contains(clip.convert(point, from: nil)) else {
            return nil
        }
        let index = table.row(at: table.convert(point, from: nil))
        guard index >= 0, let row = table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView else {
            return nil
        }
        return row.textView
    }
}
