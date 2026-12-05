package import AppKit

/// The measured variants of the reply summary in a conversation and its thread card.
nonisolated package enum ReplySummaryVariant: Equatable, Sendable {
    /// A button that can open the thread (DESIGN C53).
    case bar
    /// A count and hairline in its own thread card (DESIGN C54).
    case divider
}

/// Widths and gaps shared by the summary's faces and labels.
nonisolated package struct ReplySummaryMetrics {
    /// The side of each face.
    package let faceSide: CGFloat
    /// The gap between faces.
    package let faceGap: CGFloat
    /// The gap between the count and the last reply.
    package let labelGap: CGFloat
    /// The gap between the last face and the count.
    package let countGap: CGFloat

    /// Uses the measured C53 token values at the current text scale; the count stands `countGap` after the last face,
    /// `labelGap` unless given.
    package init(faceSide: CGFloat, faceGap: CGFloat, labelGap: CGFloat, countGap: CGFloat? = nil) {
        self.faceSide = faceSide
        self.faceGap = faceGap
        self.labelGap = labelGap
        self.countGap = countGap ?? labelGap
    }
}

/// Positions for the face stack, words, and marks of a reply summary.
nonisolated package struct ReplySummaryLayout {
    /// The cap on the button and its hover outline: Slack's bar is 600 pt wide at most.
    package static let hoverLimit: CGFloat = 600
    /// The button starts this far before its first face or label: Slack's 1 pt edge and 4 pt padding.
    package static let leadingInset: CGFloat = 5
    /// The trailing inset of the hover chevron and cue, which centres the chevron's ink 14 pt from the box's trailing
    /// edge, as Slack's arrow is.
    private static let hoverTrailingInset: CGFloat = 10.5
    /// The size of the chevron after View Thread (DESIGN C53).
    package static let cueChevronSide: CGFloat = 10
    /// The gap between the cue and its symbol.
    private static let cueToChevron: CGFloat = 4
    /// The dot leading an unread count.
    private static let unreadDot: CGFloat = 8
    /// The gap from the unread dot to the count.
    private static let unreadDotGap: CGFloat = 6
    /// The gap from the divider count to the hairline: Slack's 12 (`p-threads_flexpane__separator_count`).
    private static let dividerGap: CGFloat = 12

    /// Faces in source order, nearest the leading edge first.
    package let faces: [CGRect]
    /// The reply count.
    package let count: CGRect
    /// The last reply's label when the variant carries it.
    package let lastReply: CGRect?
    /// The last reply's bounded lane when the trailing action appears.
    package let lastReplyOnHover: CGRect?
    /// The unread dot when the variant shows one.
    package let dot: CGRect?
    /// The thread card's hairline.
    package let rule: CGRect?
    /// The bounds of the conversation bar's hover outline.
    package let hover: CGRect?
    /// The conversation bar's View Thread cue and chevron.
    package let cue: CGRect?
    /// The cue's trailing symbol.
    package let chevron: CGRect?

    /// Resolves every frame in the same flipped coordinate space and mirrors it when needed.
    package init(
        bounds: CGRect, variant: ReplySummaryVariant, faceCount: Int, countSize: CGSize, lastSize: CGSize, cueSize: CGSize = .zero,
        chevronSize: CGSize = .zero, unread: Bool = false, rightToLeft: Bool = false, metrics: ReplySummaryMetrics
    ) {
        let width = bounds.width
        let height = bounds.height
        /// Converts a box from leading-edge coordinates to the view's coordinates.
        func place(_ x: CGFloat, _ y: CGFloat, _ size: CGSize) -> CGRect {
            CGRect(x: rightToLeft ? width - x - size.width : x, y: y, width: size.width, height: size.height)
        }
        /// Centres a face or label on the line's vertical midpoint.
        func centre(_ x: CGFloat, _ size: CGSize) -> CGRect {
            place(x, (height - size.height) / 2, size)
        }
        let leading = Self.leadingInset
        if variant == .divider {
            count = centre(leading, countSize)
            let lineStart = leading + countSize.width + Self.dividerGap
            rule = place(lineStart, floor(height / 2), CGSize(width: max(width - lineStart, 0), height: 1))
            faces = []
            lastReply = nil
            lastReplyOnHover = nil
            dot = nil
            hover = nil
            cue = nil
            chevron = nil
            return
        }
        let side = metrics.faceSide
        let faceSize = CGSize(width: side, height: side)
        faces = (0..<faceCount).map { centre(leading + CGFloat($0) * (side + metrics.faceGap), faceSize) }
        let afterFaces = faceCount == 0
            ? leading : leading + CGFloat(faceCount) * side + CGFloat(faceCount - 1) * metrics.faceGap + metrics.countGap
        dot = unread ? centre(afterFaces, CGSize(width: Self.unreadDot, height: Self.unreadDot)) : nil
        let countX = unread ? afterFaces + Self.unreadDot + Self.unreadDotGap : afterFaces
        count = centre(countX, countSize)
        let lastX = countX + countSize.width + metrics.labelGap
        lastReply = centre(lastX, lastSize)
        rule = nil
        // The hover outline is the button's box, as Slack's bar draws its edge round its own 34 pt box.
        let hoverWidth = min(width, Self.hoverLimit)
        hover = place(0, 0, CGSize(width: hoverWidth, height: height))
        let end = hoverWidth - Self.hoverTrailingInset
        let chevronStart = end - chevronSize.width
        chevron = chevronSize.width > 0 && chevronStart >= lastX ? centre(chevronStart, chevronSize) : nil
        let cueEnd = chevron == nil ? end : chevronStart - Self.cueToChevron
        let cueStart = max(lastX, cueEnd - cueSize.width)
        let cueWidth = cueEnd - cueStart
        cue = cueWidth > 0 ? centre(cueStart, CGSize(width: cueWidth, height: cueSize.height)) : nil
        let actionStart = cue != nil ? cueStart : chevron.map { _ in chevronStart }
        let lastEnd = actionStart.map { $0 - metrics.labelGap } ?? lastX + lastSize.width
        let lastWidth = min(lastSize.width, max(0, lastEnd - lastX))
        lastReplyOnHover = lastWidth > 0 ? centre(lastX, CGSize(width: lastWidth, height: lastSize.height)) : nil
    }
}
