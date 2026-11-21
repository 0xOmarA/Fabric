package import AppKit

/// The measured rich confirmation inside a conversation (DESIGN.md C68).
nonisolated package struct AppKitConfirmationLayout: Equatable {
    /// The card's fixed measure.
    package static let width: CGFloat = 520
    /// The inset at either side of the title, preview and actions.
    package static let inset: CGFloat = 28
    /// The radius of the confirmation card.
    package static let radius: CGFloat = 8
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
    /// Space between the cancel and confirm actions.
    private static let actionGap: CGFloat = 12
    /// Space under the action row.
    private static let bottomInset: CGFloat = 24

    /// The question and preview use this width.
    package static var contentWidth: CGFloat { width - inset * 2 }

    /// The visible title.
    package let title: CGRect
    /// The question the user must answer.
    package let sentence: CGRect
    /// The bordered preview.
    package let preview: CGRect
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
    package init(titleInkHeight: CGFloat, questionHeight: CGFloat, previewHeight: CGFloat, cancellation: CGSize, confirmation: CGSize) {
        let measure = Self.contentWidth
        let title = CGRect(x: Self.inset, y: Self.titleTop, width: measure - Self.titleClearance, height: titleInkHeight + Self.titleExtra)
        let sentence = CGRect(x: Self.inset, y: title.maxY + Self.questionGap, width: measure, height: questionHeight)
        let preview = CGRect(x: Self.inset, y: sentence.maxY + Self.previewGap, width: measure, height: previewHeight)
        let buttonTop = preview.maxY + AppKitFormLayout.footerGap
        let delete = CGRect(x: preview.maxX - confirmation.width, y: buttonTop, width: confirmation.width, height: confirmation.height)
        let cancel = CGRect(x: delete.minX - Self.actionGap - cancellation.width, y: buttonTop, width: cancellation.width, height: cancellation.height)
        let closeSide = AppKitFormLayout.closeTarget
        self.title = title
        self.sentence = sentence
        self.preview = preview
        self.delete = delete
        self.cancel = cancel
        close = CGRect(x: preview.maxX - closeSide, y: title.midY - closeSide / 2, width: closeSide, height: closeSide)
        height = max(delete.maxY, cancel.maxY) + Self.bottomInset
    }
}
