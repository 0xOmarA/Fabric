package import AppKit
package import FabricPresentation
internal import FabricCore
internal import FabricStrings
internal import FabricSync

/// What the composer's upload row says (DESIGN.md 3.11.8): while any own upload of the card is running, "Uploading
/// design.pdf" or "Uploading 3 files" with the combined share of bytes sent.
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

    /// The percentage as the row shows it: "40%".
    package var percentage: String {
        fraction.formatted(.percent.precision(.fractionLength(0)))
    }
}

/// The upload row (DESIGN.md 3.11.8): a context band at the top of the message box with the label in 13 pt
/// `composerText`, the percentage on the trailing side in `composerPlaceholder` with tabular figures, and a 2 pt `accent`
/// bar along the band's rule.
package final class ComposerUploadRow: ComposerBandView {
    /// The label.
    private let label = NSTextField(labelWithString: "")
    /// The percentage.
    private let percentage = NSTextField(labelWithString: "")
    /// The progress bar.
    private let bar = ComposerFillView(fill: .accent, radius: 1)
    /// The share shown.
    package private(set) var fraction = 0.0

    /// An empty upload row.
    package init() {
        super.init(ruled: true)
        label.font = FabricFont.font(.composerFillQuote)
        label.textColor = FabricColor.color(.composerText)
        label.lineBreakMode = .byTruncatingMiddle
        percentage.font = FabricFont.font(.messageTime)
        percentage.textColor = FabricColor.color(.composerPlaceholder)
        percentage.alignment = .right
        addSubview(label)
        addSubview(percentage)
        addSubview(bar)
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
        setAccessibilityLabel(uploads.label)
        setAccessibilityValue(uploads.percentage)
        needsLayout = true
    }

    /// The label at the text's inset, the percentage at the trailing inset, the bar along the rule.
    override package func layout() {
        super.layout()
        let percentWidth: CGFloat = 44
        let inner = bounds.height - 1
        let inset = ComposerLayout.textInset
        percentage.frame = CGRect(x: bounds.width - inset - percentWidth, y: ((inner - 17) / 2).rounded(), width: percentWidth, height: 17)
        label.frame = CGRect(x: inset, y: ((inner - 17) / 2).rounded(), width: max(percentage.frame.minX - inset - 8, 0), height: 17)
        bar.frame = CGRect(x: 0, y: bounds.height - 2, width: (bounds.width * fraction).rounded(), height: 2)
    }
}
