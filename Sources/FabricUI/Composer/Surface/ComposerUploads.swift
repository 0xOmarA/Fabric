package import AppKit
package import FabricPresentation
internal import FabricCore
internal import FabricStrings
internal import FabricSync

/// What the composer's upload pill says (DESIGN.md 3.11.8, Slack's `composer/020`): while any own upload of the card is
/// running, "Uploading design.pdf" or "Uploading 3 files" with the combined share of bytes sent, and "Finishing…" in
/// place of 100% once every byte has gone and the server has not answered yet.
///
/// The share counts the bytes the system's networking took from the app (URL loading's `didSendBodyData`); no system API
/// tells a client which of them the server acknowledged, and the connection's buffers can hold megabytes, so a body
/// handed over whole may still be on its way. That is why the last stretch says "Finishing…" rather than 100%: the
/// upload is done only when the server answers, and then the pill goes.
///
/// ```swift
/// let uploads = ComposerUploads(items: timeline.displayed) // nil when nothing uploads
/// ```
nonisolated package struct ComposerUploads: Sendable, Equatable {
    /// "Uploading design.pdf" or "Uploading 3 files".
    package let label: String
    /// The bytes sent of all the running uploads, 0 to 1.
    package let fraction: Double

    /// A summary from its parts.
    package init(label: String, fraction: Double) {
        self.label = label
        self.fraction = fraction
    }

    /// The summary of the uploads among `items` (the card's rows: its own echoes in `uploading`), or `nil` when none runs.
    package init?(items: [TimelineItem]) {
        var names: [String] = []
        var done: Int64 = 0
        var total: Int64 = 0
        for item in items {
            guard case .outgoing(let echo) = item.content, case .uploading(let sent, let size) = echo.phase else {
                continue
            }
            names.append(echo.body?.revealForDisplay() ?? "")
            done += max(sent, 0)
            total += max(size, 0)
        }
        guard let first = names.first else {
            return nil
        }
        let label = names.count == 1 ? L10n.composerUploadingOne(name: first) : L10n.composerUploadingMany(count: names.count)
        self.init(label: label, fraction: total > 0 ? min(Double(done) / Double(total), 1) : 0)
    }

    /// Every byte of the running uploads was handed over and the server has not answered: the share is no longer news.
    package var finishing: Bool {
        fraction >= 1
    }

    /// What the pill's trailing end says: the percentage, "40%", or "Finishing…" once every byte went.
    package var percentage: String {
        finishing ? L10n.composerUploadFinishing() : fraction.formatted(.percent.precision(.fractionLength(0)))
    }
}

/// Slack's upload toast (`composer/020`): a pill centred above the message box, over the list, in `uploadPill` with
/// "Uploading design.pdf" in white 15 pt bold and the combined percentage at its trailing end, while any own upload sent
/// from the card runs. It is not part of the box, so the box keeps its height while files upload.
package final class ComposerUploadPill: ComposerFillView {
    /// The pill's height, Slack's 28 pt.
    package static let height: CGFloat = 28
    /// The pill's bottom edge above the box's top edge.
    package static let gapAboveBox: CGFloat = 14
    /// The label's inset from the pill's leading edge.
    package static let leadingPadding: CGFloat = 24
    /// The percentage's inset from the pill's trailing edge.
    package static let trailingPadding: CGFloat = 16
    /// Between the label and the percentage.
    package static let labelGap: CGFloat = 40
    /// The label.
    package let label = NSTextField(labelWithString: "")
    /// The percentage.
    package let percentage = NSTextField(labelWithString: "")
    /// The share shown.
    package private(set) var fraction = 0.0

    /// An empty pill.
    package init() {
        super.init(fill: .uploadPill, radius: Self.height / 2)
        let font = FabricFont.font(size: 15, weight: .bold, design: .standard)
        for field in [label, percentage] {
            field.font = font
            field.textColor = FabricColor.color(.onPrimary)
            field.maximumNumberOfLines = 1
            addSubview(field)
        }
        label.lineBreakMode = .byTruncatingMiddle
        percentage.alignment = .right
        percentage.font = FabricFont.font(size: 15, weight: .bold, design: .monospacedDigits)
        identifier = NSUserInterfaceItemIdentifier("fabric.part.composer-upload")
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows `uploads`.
    package func show(_ uploads: ComposerUploads) {
        label.stringValue = uploads.label
        percentage.stringValue = uploads.percentage
        fraction = uploads.fraction
        // VoiceOver reads the label, then the value: "Uploading design.pdf, 40%", then "Uploading design.pdf, Finishing…".
        setAccessibilityLabel(uploads.label)
        setAccessibilityValue(uploads.percentage)
        needsLayout = true
    }

    /// The pill's width for what it shows, at most `limit`: the label and the percentage with Slack's padding.
    package func width(limit: CGFloat) -> CGFloat {
        let label = self.label.attributedStringValue.size().width.rounded(.up) + 4
        let percent = Self.percentWidth(percentage.font)
        return min(Self.leadingPadding + label + Self.labelGap + percent + Self.trailingPadding, max(limit, 0))
    }

    /// The width the wider of "100%" and "Finishing…" takes in `font`, so the label stays put while the share counts up
    /// and when it turns to "Finishing…".
    private static func percentWidth(_ font: NSFont?) -> CGFloat {
        guard let font else {
            return 0
        }
        let widest = ["100%", L10n.composerUploadFinishing()].map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return widest.rounded(.up) + 4
    }

    /// The label from the leading padding, the percentage against the trailing padding, both centred in the pill.
    override package func layout() {
        super.layout()
        let percent = Self.percentWidth(percentage.font)
        let lineHeight: CGFloat = 20
        let top = ((bounds.height - lineHeight) / 2).rounded()
        percentage.frame = CGRect(x: bounds.width - Self.trailingPadding - percent, y: top, width: percent, height: lineHeight)
        label.frame = CGRect(x: Self.leadingPadding, y: top, width: max(percentage.frame.minX - Self.labelGap - Self.leadingPadding, 0), height: lineHeight)
    }
}
