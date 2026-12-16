package import AppKit

/// A local utility read's progress, terminal explanation or recoverable failure, beside its own Retry.
package final class ReferenceSourceStatusView: FlippedProgrammaticView {
    /// The reading inset for the utility window's status content.
    private static let inset: CGFloat = 16
    /// The notice drawn with the existing measured notice layouts.
    private let row: SetupRow

    /// Shows only the actions the current read can honour.
    package init(text: String, font: NSFont, waiting: Bool, retry: (button: NSButton, action: () -> Void)? = nil) {
        let label = SetupFormLabel(text: NSAttributedString(
            string: text, attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor]))
        let size = ReferenceWindow.sourceSize
        let width = size.width - 2 * Self.inset
        if waiting {
            let side = ProgressArcView.TrackedSize.status.side
            let spinner = ProgressArcView(side: side, variant: .tracked, animates: true, ink: { _ in .secondaryLabelColor })
            row = SetupNoticeLayout.status(label, spinner: spinner, side: side, lineHeight: SetupTextMetrics.helpLineHeight, width: width, centred: false)
        } else {
            let button = retry?.button
            if let button { button.frame.size = button.intrinsicContentSize }
            let notice = InlineNoticeView(
                sentence: label, tint: .secondaryLabelColor, placement: .retry, actions: button.map { [$0] } ?? [],
                showsMarker: retry != nil, retryAction: retry?.action)
            row = SetupRow(kind: .notice, height: notice.height(forWidth: width), views: [notice]) { frame in
                notice.frame = frame
            }
        }
        super.init(frame: CGRect(origin: .zero, size: size))
        row.views.forEach(addSubview)
    }

    /// Places the status where the document normally begins.
    override package func layout() {
        super.layout()
        let inset = Self.inset
        let width = max(0, bounds.width - 2 * inset)
        let height = (row.views.first as? InlineNoticeView)?.height(forWidth: width) ?? row.height
        row.place(CGRect(x: inset, y: inset, width: width, height: height))
    }
}
