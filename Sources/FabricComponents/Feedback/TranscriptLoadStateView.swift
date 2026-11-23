package import AppKit

/// What a conversation's transcript says while it has no row to show: that its messages are being loaded, with the
/// kit's indeterminate arc beside the sentence, or why they could not be loaded, with the shared inline notice and its
/// Retry. A transcript with rows shows nothing here. The host decides the state from its model and supplies the words.
///
/// ```swift
/// let state = TranscriptLoadStateView(font: font, ink: .secondaryLabelColor, arcInk: { _ in .secondaryLabelColor })
/// state.showWaiting("Loading messages…")
/// state.showFailure(makeInlineRetryNotice(sentence: "Couldn't load messages.", retry: retry, appearance: appearance))
/// ```
package final class TranscriptLoadStateView: NSView {
    /// The state on screen.
    nonisolated package enum State: Sendable, Equatable {
        /// Nothing: the transcript has rows, or the wait is still inside C38's clear first 150 ms.
        case hidden
        /// The messages are being loaded.
        case waiting
        /// Loading them failed; the notice says why and offers Retry when the read can be asked again.
        case failed
    }

    /// The widest the sentence or notice is set, C38's card measure.
    nonisolated package static let measure: CGFloat = ContentStateView.cardMeasure
    /// The space between the arc and the sentence.
    nonisolated package static let arcGap: CGFloat = TranscriptOverlayMetrics.gap

    /// The arc beside the waiting sentence; decorative, since the sentence says what is waiting.
    package let arc: ProgressArcView
    /// The waiting sentence.
    package let sentence = NSTextField(labelWithString: "")
    /// The failure notice while failed.
    package private(set) var notice: InlineNoticeView?
    /// What it shows.
    package private(set) var state = State.hidden

    /// A hidden state whose waiting line is set in `font` and `ink`, its arc drawn in `arcInk`.
    package init(font: NSFont, ink: NSColor, arcInk: @escaping (NSAppearance) -> NSColor) {
        arc = ProgressArcView(animates: true, ink: arcInk)
        super.init(frame: .zero)
        sentence.font = font
        sentence.textColor = ink
        sentence.lineBreakMode = .byTruncatingTail
        sentence.cell?.setAccessibilityRole(.staticText)
        addSubview(arc)
        addSubview(sentence)
        isHidden = true
    }

    /// Built in code only.
    package required init?(coder: NSCoder) { nil }

    /// Top-down, as the transcript lays out.
    override package var isFlipped: Bool { true }

    /// Says that the messages are being loaded, in `text`.
    package func showWaiting(_ text: String) {
        removeNotice()
        sentence.stringValue = text
        sentence.setAccessibilityLabel(text)
        arc.isHidden = false
        sentence.isHidden = false
        arc.animates = true
        state = .waiting
        isHidden = false
        needsLayout = true
    }

    /// Says why the messages could not be loaded with `notice`, which carries its own Retry when one is offered.
    package func showFailure(_ notice: InlineNoticeView) {
        removeNotice()
        arc.isHidden = true
        arc.animates = false
        sentence.isHidden = true
        self.notice = notice
        addSubview(notice)
        state = .failed
        isHidden = false
        needsLayout = true
    }

    /// Shows nothing.
    package func hide() {
        removeNotice()
        arc.animates = false
        state = .hidden
        isHidden = true
    }

    /// Takes the previous failure notice out.
    private func removeNotice() {
        notice?.removeFromSuperview()
        notice = nil
    }

    /// The arc and sentence as one centred line, or the notice centred at the card measure, in the middle of the
    /// transcript.
    override package func layout() {
        super.layout()
        let available = max(0, min(bounds.width - 2 * TranscriptOverlayMetrics.inset, Self.measure))
        if let notice {
            let height = notice.height(forWidth: available)
            let width = Self.narrowestWidth(of: notice, keeping: height, within: available)
            notice.frame = CGRect(
                x: ((bounds.width - width) / 2).rounded(), y: ((bounds.height - height) / 2).rounded(), width: width, height: height)
            return
        }
        let side = arc.bounds.width
        let textWidth = min(sentence.fittingSize.width, max(0, available - side - Self.arcGap))
        let textHeight = sentence.fittingSize.height
        let lineHeight = max(textHeight, side)
        let x = ((bounds.width - (side + Self.arcGap + textWidth)) / 2).rounded()
        let y = ((bounds.height - lineHeight) / 2).rounded()
        arc.frame = CGRect(x: x, y: y + ((lineHeight - side) / 2).rounded(), width: side, height: side)
        sentence.frame = CGRect(x: x + side + Self.arcGap, y: y + ((lineHeight - textHeight) / 2).rounded(), width: textWidth, height: textHeight)
    }

    /// The narrowest whole-point width up to `available` at which `notice` is still `height` tall, so the centred notice
    /// keeps its sentence and Retry together rather than spreading them across the measure.
    private static func narrowestWidth(of notice: InlineNoticeView, keeping height: CGFloat, within available: CGFloat) -> CGFloat {
        var low: CGFloat = 0
        var high = available.rounded(.up)
        while high - low > 1 {
            let middle = ((low + high) / 2).rounded()
            if notice.height(forWidth: middle) <= height {
                high = middle
            } else {
                low = middle
            }
        }
        return min(high, available)
    }

    /// Only the notice's controls take clicks; the empty transcript under the state keeps its own.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let notice, let hit = super.hitTest(point), hit !== self, hit !== notice else {
            return nil
        }
        return hit
    }
}
