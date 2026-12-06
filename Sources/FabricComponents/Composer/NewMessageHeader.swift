package import AppKit

/// Lays out the New Message title, recipients and optional feedback above the conversation (DESIGN 3.17.1).
package enum NewMessageHeader {
    /// The fixed title band, down to its rule.
    nonisolated package static let titleHeight: CGFloat = 47
    /// Where the title's centre stands below the band's top.
    nonisolated private static let titleCentre: CGFloat = 22
    /// A one-line recipient field has this pitch before it grows.
    nonisolated package static let recipientHeight: CGFloat = PeopleTokenLayout.compactHeight + 2 * recipientInset
    /// Space above and below the recipient chips.
    nonisolated private static let recipientInset: CGFloat = 12
    /// The full suggestion panel width including its overhang: the least it is; a host widens it to its widest row, up to
    /// the header's trailing inset.
    nonisolated package static let suggestionsWidth: CGFloat = 360
    /// The title and text align with the conversation.
    private static let inset: CGFloat = 20
    /// The gap after the recipient field's caption.
    private static let recipientGap: CGFloat = 14
    /// The notice's space above and below.
    private static let feedbackInset: CGFloat = 10

    /// Installs the header and leaves the caller the constraint that collapses a hidden notice.
    package static func attach(
        header: NSView, to overlay: NSView, title: NSView, titleRule: NSView, cancel: NSView, recipientLabel: NSView, recipients: NSView, divider: NSView,
        notice: NSView, suggestions: NSView, suggestionsGap: CGFloat, suggestionsOverhang: CGFloat
    ) -> NSLayoutConstraint {
        overlay.addSubview(header)
        for view in [title, titleRule, cancel, recipientLabel, recipients, divider, notice] {
            view.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(view)
        }
        suggestions.translatesAutoresizingMaskIntoConstraints = false
        overlay.addSubview(suggestions)
        let noticeBottom = notice.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -feedbackInset)
        noticeBottom.priority = .defaultHigh
        let line = ComposerFieldMetrics.edge
        // The panel keeps its least width unless its host widens it, and never passes the header's trailing inset.
        let least = suggestions.widthAnchor.constraint(equalToConstant: suggestionsWidth - 2 * suggestionsOverhang)
        least.priority = .defaultLow
        let inside = suggestions.trailingAnchor.constraint(lessThanOrEqualTo: header.trailingAnchor, constant: -(inset + suggestionsOverhang))
        inside.priority = .init(999)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: overlay.topAnchor),
            header.leadingAnchor.constraint(equalTo: overlay.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: overlay.trailingAnchor),
            title.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: inset),
            title.trailingAnchor.constraint(lessThanOrEqualTo: cancel.leadingAnchor, constant: -recipientGap),
            title.centerYAnchor.constraint(equalTo: header.topAnchor, constant: titleCentre),
            // Slack rules the title band off from the To row across the pane's full width.
            titleRule.bottomAnchor.constraint(equalTo: header.topAnchor, constant: titleHeight),
            titleRule.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            titleRule.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            titleRule.heightAnchor.constraint(equalToConstant: line),
            cancel.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -inset),
            cancel.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            recipientLabel.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: inset),
            recipientLabel.firstBaselineAnchor.constraint(equalTo: recipients.firstBaselineAnchor),
            recipients.leadingAnchor.constraint(equalTo: recipientLabel.trailingAnchor, constant: recipientGap),
            recipients.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -inset),
            recipients.topAnchor.constraint(equalTo: header.topAnchor, constant: titleHeight + recipientInset),
            divider.topAnchor.constraint(equalTo: recipients.bottomAnchor, constant: recipientInset),
            divider.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            // Slack draws no rule under the To row; the divider only ends the row.
            divider.heightAnchor.constraint(equalToConstant: 0),
            divider.bottomAnchor.constraint(lessThanOrEqualTo: header.bottomAnchor),
            notice.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: feedbackInset),
            notice.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: inset),
            notice.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -inset),
            noticeBottom,
            suggestions.leadingAnchor.constraint(equalTo: recipients.leadingAnchor),
            suggestions.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: suggestionsGap),
            suggestions.widthAnchor.constraint(greaterThanOrEqualToConstant: suggestionsWidth - 2 * suggestionsOverhang),
            least, inside,
        ])
        return header.bottomAnchor.constraint(equalTo: divider.bottomAnchor)
    }
}

/// A New Message overlay lets the underlying conversation receive clicks outside its visible content.
package final class NewMessageOverlayView: NSView {
    /// Handles Escape from any descendant field.
    package var onCancel: (() -> Bool)?
    /// The host supplies the active header and suggestion bounds.
    package var passesThrough: ((CGPoint) -> Bool)?
    /// The host hears when the header's fitting height changes.
    package var onLayout: (() -> Void)?

    /// Layout and hit regions are measured from the top leading edge.
    override package var isFlipped: Bool { true }

    /// Offers only the header and suggestions to AppKit's hit test.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        let local = CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)
        return passesThrough?(local) == true ? nil : super.hitTest(point)
    }

    /// Reports the mounted header's geometry.
    override package func layout() {
        super.layout()
        onLayout?()
    }

    /// Escape routes to the pane before AppKit tries the underlying conversation.
    override package func cancelOperation(_ sender: Any?) {
        if onCancel?() != true { super.cancelOperation(sender) }
    }
}
