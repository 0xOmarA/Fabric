package import AppKit

/// The C69 warning mark, sentence and available actions under a field or the content they describe.
package final class InlineNoticeView: NSView {
    /// The two placements of the native inline notice.
    package enum Placement {
        /// The sign-in field's fixed text line, followed by native links on their own rows.
        case field(textInset: CGFloat, fontDescender: CGFloat)
        /// A local retry stays by the sentence if both fit, otherwise below it.
        case retry
    }

    /// The point metrics measured from the field and inline error lines.
    nonisolated private enum Metrics {
        /// The mark begins this far inside a sign-in field.
        static let fieldMarkInset: CGFloat = 1.5
        /// The mark-to-text distance.
        static let markGap: CGFloat = 3.5
        /// The text inset of the standard wrapping label.
        static let retryTextInset: CGFloat = 2
        /// Extra width needed by that label's native cell.
        static let labelAllowance: CGFloat = 4
        /// The smallest full wrapping label.
        static let minimumTextWidth: CGFloat = 40
        /// Space between a sentence and an inline action.
        static let actionGap: CGFloat = 8
        /// Space above wrapped retry.
        static let retryDrop: CGFloat = 6
        /// Space between rows of sign-in actions.
        static let fieldRowGap: CGFloat = 4
        /// The standard line's initial frame until a host provides its width.
        static let initialSize = CGSize(width: 400, height: 22)
    }

    /// A sign-in field message uses an 18 pt pitched label.
    nonisolated package static let fieldLineHeight: CGFloat = 18

    /// The triangle speaks through the sentence.
    package let glyph = NSImageView()
    /// The caller's styled, wrapping field label.
    package let sentence: NSTextField
    /// The actual native actions supported by the current state.
    package let actionControls: [NSButton]
    /// Try Again, when this placement uses a retry.
    package var retry: NSButton? {
        if case .retry = placement {
            return actionControls.first
        }
        return nil
    }
    /// Whether Try Again fits beside the sentence at this width.
    package private(set) var retryBesideSentence = true
    /// The line's height after placement.
    package private(set) var contentHeight: CGFloat = 0
    /// Whether this message has a weather mark.
    private let showsMarker: Bool
    /// The placement and text style resolved for the host.
    private let placement: Placement
    /// An optional callback attached by the kit to a local retry.
    private let retryAction: (() -> Void)?

    /// Creates the native, clickable children once. Field link targets are already configured by the host.
    package init(
        sentence: NSTextField, tint: NSColor, placement: Placement, actions: [NSButton] = [],
        showsMarker: Bool = true, retryAction: (() -> Void)? = nil
    ) {
        self.sentence = sentence
        self.placement = placement
        self.showsMarker = showsMarker
        self.retryAction = retryAction
        actionControls = actions
        super.init(frame: CGRect(origin: .zero, size: Metrics.initialSize))
        glyph.image = RefusalTriangle.image()
        glyph.isHidden = !showsMarker
        glyph.imageScaling = .scaleNone
        glyph.contentTintColor = tint
        glyph.setAccessibilityElement(false)
        glyph.cell?.setAccessibilityElement(false)
        if retryAction != nil, let retry {
            retry.target = self
            retry.action = #selector(invokeRetry(_:))
        }
        // A local retry came first in AppKit's subview order. The sign-in links follow their sentence.
        if let retry {
            addSubview(retry)
        }
        addSubview(glyph)
        addSubview(sentence)
        if case .field = placement {
            actions.forEach { addSubview($0) }
        }
    }

    /// Notices are created with resolved text and actions.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The text sits inside the field's top-down geometry.
    override package var isFlipped: Bool { true }

    /// Uses the same measurements for the host's height request and the resulting layout.
    package func height(forWidth width: CGFloat) -> CGFloat {
        geometry(forWidth: width).height
    }

    /// Places the shared warning mark on the first line's baseline.
    override package func layout() {
        super.layout()
        let geometry = geometry(forWidth: bounds.width)
        contentHeight = geometry.height
        retryBesideSentence = geometry.beside
        sentence.frame = geometry.sentence
        glyph.frame = geometry.mark
        for (action, origin) in zip(actionControls, geometry.actions) {
            action.frame.origin = origin
        }
    }

    /// The default native click, keyboard and VoiceOver target for retry.
    @objc private func invokeRetry(_ sender: NSButton) {
        retryAction?()
    }

    /// The native text and action frames with their shared total height.
    private struct Geometry {
        /// The triangle frame.
        let mark: CGRect
        /// The sentence frame.
        let sentence: CGRect
        /// Action origins in reading order.
        let actions: [CGPoint]
        /// The bottom of the placed content.
        let height: CGFloat
        /// Whether retry is at the end of the sentence.
        let beside: Bool
    }

    /// Starts each sentence a measured distance after its own triangle.
    private func geometry(forWidth width: CGFloat) -> Geometry {
        let mark = RefusalTriangle.size
        let markX: CGFloat
        let textX: CGFloat
        let textY: CGFloat
        let textWidth: CGFloat
        let textHeight: CGFloat
        let baseline: CGFloat
        let origins: [CGPoint]
        let height: CGFloat
        let beside: Bool
        switch placement {
        case .field(let inset, let descender):
            markX = Metrics.fieldMarkInset
            textX = markX + mark.width + Metrics.markGap - inset
            textY = 0
            textWidth = max(width - textX, 0)
            let measured = sentence.cell?.cellSize(forBounds: CGRect(x: 0, y: 0, width: textWidth, height: .greatestFiniteMagnitude)).height ?? 0
            textHeight = max(Self.fieldLineHeight, measured.rounded(.up))
            baseline = Self.fieldLineHeight + descender
            let flow = NoticeActionFlow.place(sizes: actionControls.map { $0.frame.size }, from: textX, to: width, gap: Metrics.actionGap, rowGap: Metrics.fieldRowGap)
            origins = flow.origins.map { CGPoint(x: $0.x, y: textHeight + Metrics.actionGap + $0.y) }
            height = textHeight + (origins.isEmpty ? 0 : Metrics.actionGap + flow.height)
            beside = false
        case .retry:
            markX = 0
            textX = showsMarker ? mark.width + Metrics.markGap - Metrics.retryTextInset : 0
            let natural = sentence.attributedStringValue.size().width.rounded(.up) + Metrics.labelAllowance
            let retryWidth = retry.map { $0.frame.width + Metrics.actionGap } ?? 0
            beside = retry == nil || textX + natural + retryWidth <= width
            let available = width - textX - (beside ? retryWidth : 0)
            textWidth = max(Metrics.minimumTextWidth, beside ? min(natural, available) : available)
            let size = sentence.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude))
            textHeight = size.height.rounded(.up)
            // NSTextField's native baseline accessor uses its current frame.
            sentence.frame = CGRect(x: textX, y: 0, width: textWidth, height: textHeight)
            let textBaseline = sentence.firstBaselineOffsetFromTop
            let actionBaseline = retry?.contentTitleBaselineFromTop ?? 0
            baseline = retry != nil && beside ? max(textBaseline, actionBaseline) : textBaseline
            textY = baseline - textBaseline
            if let retry {
                let origin = beside
                    ? CGPoint(x: textX + textWidth + Metrics.actionGap, y: baseline - actionBaseline)
                    : CGPoint(x: textX, y: textHeight + Metrics.retryDrop)
                origins = [origin]
                height = max(textY + textHeight, origin.y + retry.frame.height)
            } else {
                origins = []
                height = textHeight
            }
        }
        return Geometry(
            mark: CGRect(origin: CGPoint(x: markX, y: (baseline - mark.height).rounded()), size: mark),
            sentence: CGRect(x: textX, y: textY, width: textWidth, height: textHeight), actions: origins, height: height, beside: beside)
    }
}

/// Native rows of notice links wrap in reading order when the next action would leave the column.
nonisolated package enum NoticeActionFlow {
    /// Origins and total height of the caller's measured controls.
    package static func place(
        sizes: [CGSize], from start: CGFloat, to end: CGFloat, gap: CGFloat, rowGap: CGFloat
    ) -> (origins: [CGPoint], height: CGFloat) {
        var origins: [CGPoint] = []
        var x = start
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for size in sizes {
            if x > start, x + size.width > end {
                x = start
                y += rowHeight + rowGap
                rowHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + gap
            rowHeight = max(rowHeight, size.height)
        }
        return (origins, sizes.isEmpty ? 0 : y + rowHeight)
    }
}
