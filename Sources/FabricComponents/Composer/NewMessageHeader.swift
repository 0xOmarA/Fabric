package import AppKit

/// Lays out the New Message title, recipients and optional feedback above the conversation (DESIGN 3.17.1).
package enum NewMessageHeader {
    /// The fixed title band, down to its rule.
    nonisolated private static let titleHeight: CGFloat = 47
    /// Where the title's centre stands below the band's top.
    nonisolated private static let titleCentre: CGFloat = 22
    /// The title and one recipient line, before any notice or wrapping chips.
    nonisolated package static let minimumHeight = titleHeight + PeopleTokenLayout.compactHeight + 2 * recipientInset
    /// Space above and below the recipient chips.
    nonisolated package static let recipientInset: CGFloat = 12
    /// The title and text align with the conversation.
    private static let inset: CGFloat = 20
    /// The gap after the recipient field's caption.
    private static let recipientGap: CGFloat = 14
    /// The notice's space above and below.
    private static let feedbackInset: CGFloat = 10

    /// Installs the header and leaves the caller the constraint that collapses a hidden notice.
    package static func attach(
        header: NSView, to overlay: NewMessageOverlayView, title: NSView, titleRule: NSView, cancel: NSView, recipientLabel: NSView, recipients: NSView,
        notice: NSView, suggestions: NSView, suggestionsGap: CGFloat, suggestionsOverhang: CGFloat
    ) -> NSLayoutConstraint {
        overlay.addSubview(header)
        // Keep the input and earlier recipients reachable without letting a
        // long paste cover the composer. The scroller sits in the outer inset.
        let viewport = NSScrollView()
        viewport.drawsBackground = false
        viewport.hasVerticalScroller = true
        viewport.autohidesScrollers = true
        viewport.scrollerStyle = .overlay
        viewport.verticalScrollElasticity = .none
        let document = FlippedContainerView()
        document.translatesAutoresizingMaskIntoConstraints = false
        viewport.documentView = document
        recipients.translatesAutoresizingMaskIntoConstraints = false
        recipients.setContentCompressionResistancePriority(.required, for: .vertical)
        document.addSubview(recipients)
        let fit = viewport.heightAnchor.constraint(equalTo: document.heightAnchor)
        fit.priority = NSLayoutConstraint.Priority(749)
        let limit = viewport.heightAnchor.constraint(lessThanOrEqualToConstant: overlay.recipientHeight)
        overlay.recipientLimit = limit
        // A wide suggestion must truncate inside the field, without taking
        // the caption's space or changing where the chips wrap.
        recipientLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        recipientLabel.setContentHuggingPriority(.required, for: .horizontal)
        for view in [title, titleRule, cancel, recipientLabel, viewport, notice] {
            view.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(view)
        }
        suggestions.translatesAutoresizingMaskIntoConstraints = false
        overlay.addSubview(suggestions)
        let noticeBottom = notice.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -feedbackInset)
        noticeBottom.priority = .defaultHigh
        let line = ComposerFieldMetrics.edge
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
            recipientLabel.firstBaselineAnchor.constraint(equalTo: viewport.topAnchor, constant: recipients.firstBaselineOffsetFromTop),
            viewport.leadingAnchor.constraint(equalTo: recipientLabel.trailingAnchor, constant: recipientGap),
            viewport.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: suggestionsOverhang - inset),
            viewport.topAnchor.constraint(equalTo: header.topAnchor, constant: titleHeight + recipientInset),
            fit, limit,
            document.leadingAnchor.constraint(equalTo: viewport.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: viewport.contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: viewport.contentView.topAnchor),
            recipients.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            recipients.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -suggestionsOverhang),
            recipients.topAnchor.constraint(equalTo: document.topAnchor),
            recipients.bottomAnchor.constraint(equalTo: document.bottomAnchor),
            header.bottomAnchor.constraint(greaterThanOrEqualTo: viewport.bottomAnchor, constant: recipientInset),
            notice.topAnchor.constraint(equalTo: viewport.bottomAnchor, constant: recipientInset + feedbackInset),
            notice.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: inset),
            notice.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -inset),
            noticeBottom,
            suggestions.leadingAnchor.constraint(equalTo: viewport.leadingAnchor),
            suggestions.topAnchor.constraint(equalTo: header.bottomAnchor, constant: suggestionsGap - recipientInset),
            suggestions.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -(inset + suggestionsOverhang)),
        ])
        return header.bottomAnchor.constraint(equalTo: viewport.bottomAnchor, constant: recipientInset)
    }
}

/// A New Message overlay lets the underlying conversation receive clicks outside its visible content.
package final class NewMessageOverlayView: NSView {
    fileprivate var recipientLimit: NSLayoutConstraint?

    /// Allow up to a quarter of the card for full lines of recipients.
    fileprivate var recipientHeight: CGFloat {
        let pitch = PeopleTokenLayout.compactHeight + PeopleTokenLayout.lineGap
        let lines = min(6, max(2, floor((bounds.height / 4 + PeopleTokenLayout.lineGap) / pitch)))
        return lines * pitch - PeopleTokenLayout.lineGap
    }

    override package func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if let limit = recipientLimit, limit.constant != recipientHeight { limit.constant = recipientHeight }
    }

    /// Handles Escape from any descendant field.
    package var onCancel: (() -> Bool)?
    /// The host supplies the active header and suggestion bounds.
    package var passesThrough: ((CGPoint) -> Bool)?
    /// The host measures the draft and returns whether the suggestions changed height.
    package var onLayout: (() -> Bool)?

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
        // The available rows depend on the laid-out header and draft. If that count
        // changed, apply the new outer panel frame before laying out its children.
        if onLayout?() == true { super.layout() }
    }

    /// Escape routes to the pane before AppKit tries the underlying conversation.
    override package func cancelOperation(_ sender: Any?) {
        if onCancel?() != true { super.cancelOperation(sender) }
    }
}
