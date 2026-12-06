public import AppKit

/// The search field, inline read state and table viewport of the Members tab.
open class DetailsMembersSurface: NSView {
    /// The sheet's side alignment.
    private let inset: CGFloat
    /// Height of the first viewport proposal before its sheet lays out.
    private static let initialHeight: CGFloat = 400

    /// Uses the Details sheet's inset for Find members and its feedback.
    package init(inset: CGFloat) {
        self.inset = inset
        super.init(frame: CGRect(x: 0, y: 0, width: ConversationDetailsHeaderMetrics.sheetWidth, height: Self.initialHeight))
    }

    /// The sheet supplies the table and the native controls.
    public required init?(coder: NSCoder) { nil }

    /// Positions the search and its feedback before fitting the rest of the member list.
    package func fitMembers(find: NSView, results: NSView, feedbackBottom: (CGRect, CGFloat) -> CGFloat) {
        let field = CGRect(
            x: inset - MemberLookupFieldMetrics.outset, y: MemberLookupFieldMetrics.top,
            width: max(bounds.width - 2 * (inset - MemberLookupFieldMetrics.outset), 0), height: MemberLookupFieldMetrics.height)
        find.frame = isFlipped ? field : CGRect(x: field.minX, y: bounds.height - field.maxY, width: field.width, height: field.height)
        let top = feedbackBottom(field, field.maxY + MemberLookupFieldMetrics.gap)
        results.frame = CGRect(x: 0, y: isFlipped ? top : 0, width: bounds.width, height: max(bounds.height - top, 0))
    }
}
