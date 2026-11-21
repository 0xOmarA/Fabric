package import AppKit

/// The measured rich confirmation inside a conversation (DESIGN.md C68).
nonisolated package struct AppKitConfirmationLayout: Equatable {
    /// The card's fixed measure.
    package static let width: CGFloat = 520
    /// The inset at either side of the title, preview and actions.
    package static let inset: CGFloat = 28
    /// The shared radius of the card and its preview outline.
    package static let radius: CGFloat = 8
    /// The square sender picture inside the preview.
    package static let portraitSide: CGFloat = 20
    /// The title starts this far from the card's top.
    private static let titleTop: CGFloat = 20
    /// Extra vertical space around the title's ink.
    private static let titleExtra: CGFloat = 2
    /// Room at the title's trailing edge for Close.
    private static let titleClearance: CGFloat = 36
    /// Space below the title before the question.
    private static let questionGap: CGFloat = 12
    /// Space below the question before the preview.
    private static let previewGap: CGFloat = 16
    /// The preview's top and bottom insets.
    private static let previewInset: CGFloat = 12
    /// The sender and time occupy this height above the message.
    private static let bylineHeight: CGFloat = 22
    /// The sender picture's inset from the preview's leading edge.
    private static let portraitLeading: CGFloat = 16
    /// The sender picture's inset from the preview's top.
    private static let portraitTop: CGFloat = 13
    /// The preview's content starts after the picture and its trailing gap.
    private static let textLeading: CGFloat = 44
    /// The same margin at the right of the preview's text.
    private static let textTrailing: CGFloat = 16
    /// The horizontal gap from the name to the displayed time.
    private static let bylineGap: CGFloat = 8
    /// Adjusts the smaller time face to the byline baseline.
    private static let timeBaselineInset: CGFloat = 2
    /// Keeps the confirmation on screen for a very long message.
    private static let previewMaximumMessageHeight: CGFloat = 66
    /// Space between the cancel and confirm actions.
    private static let actionGap: CGFloat = 12
    /// Space under the action row.
    private static let bottomInset: CGFloat = 24

    /// The question and preview use this width.
    package static var contentWidth: CGFloat { width - inset * 2 }
    /// The width used to measure and draw the message in the preview.
    package static var messageWidth: CGFloat { contentWidth - textLeading - textTrailing }

    /// The visible title.
    package let title: CGRect
    /// The question the user must answer.
    package let sentence: CGRect
    /// The bordered preview.
    package let preview: CGRect
    /// The sender picture.
    package let portrait: CGRect
    /// The sender and time share this origin.
    package let byline: CGPoint
    /// The fitted message text.
    package let message: CGRect
    /// The preceding Cancel action.
    package let cancel: CGRect
    /// The trailing destructive action.
    package let delete: CGRect
    /// The close hit target beside the title.
    package let close: CGRect
    /// The fitted card height.
    package let height: CGFloat

    /// Places the existing controls and measured text from top to bottom.
    @MainActor
    package init(titleInkHeight: CGFloat, questionHeight: CGFloat, messageHeight: CGFloat, cancellation: CGSize, confirmation: CGSize) {
        let measure = Self.contentWidth
        let title = CGRect(x: Self.inset, y: Self.titleTop, width: measure - Self.titleClearance, height: titleInkHeight + Self.titleExtra)
        let sentence = CGRect(x: Self.inset, y: title.maxY + Self.questionGap, width: measure, height: questionHeight)
        let clippedMessageHeight = min(messageHeight, Self.previewMaximumMessageHeight)
        let preview = CGRect(
            x: Self.inset, y: sentence.maxY + Self.previewGap, width: measure,
            height: Self.previewInset * 2 + Self.bylineHeight + clippedMessageHeight
        )
        let byline = CGPoint(x: preview.minX + Self.textLeading, y: preview.minY + Self.previewInset)
        let buttonTop = preview.maxY + AppKitFormLayout.footerGap
        let delete = CGRect(x: preview.maxX - confirmation.width, y: buttonTop, width: confirmation.width, height: confirmation.height)
        let cancel = CGRect(x: delete.minX - Self.actionGap - cancellation.width, y: buttonTop, width: cancellation.width, height: cancellation.height)
        let closeSide = AppKitFormLayout.closeTarget
        self.title = title
        self.sentence = sentence
        self.preview = preview
        self.byline = byline
        self.delete = delete
        self.cancel = cancel
        portrait = CGRect(x: preview.minX + Self.portraitLeading, y: preview.minY + Self.portraitTop, width: Self.portraitSide, height: Self.portraitSide)
        message = CGRect(x: byline.x, y: byline.y + Self.bylineHeight, width: Self.messageWidth, height: clippedMessageHeight)
        close = CGRect(x: preview.maxX - closeSide, y: title.midY - closeSide / 2, width: closeSide, height: closeSide)
        height = max(delete.maxY, cancel.maxY) + Self.bottomInset
    }

    /// Places the smaller time beside the measured sender name.
    package func timeOrigin(nameSize: CGSize, timeHeight: CGFloat) -> CGPoint {
        CGPoint(x: byline.x + nameSize.width + Self.bylineGap, y: byline.y + nameSize.height - timeHeight - Self.timeBaselineInset)
    }
}
