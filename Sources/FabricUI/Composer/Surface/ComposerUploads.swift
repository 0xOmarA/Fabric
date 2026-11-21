package import AppKit
package import FabricComponents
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

/// Projects the current upload batch into the kit's progress pill.
package final class ComposerUploadPill: ComposerUploadProgress {
    /// The aggregate fraction the host last supplied.
    package private(set) var fraction = 0.0

    /// Supplies the app's upload roles and its finishing label.
    package init() {
        super.init(
            captionFont: FabricFont.font(size: Self.fontSize, weight: .bold, design: .standard),
            valueFont: FabricFont.font(size: Self.fontSize, weight: .bold, design: .monospacedDigits),
            ink: FabricColor.color(.onPrimary), fill: FabricColor.color(.uploadPill),
            finishing: L10n.composerUploadFinishing(), complete: "100%")
    }

    /// The composer installs the progress pill in code.
    package required init?(coder: NSCoder) { nil }

    /// Shows the progress and spoken value of the current batch.
    package func show(_ uploads: ComposerUploads) {
        fraction = uploads.fraction
        show(caption: uploads.label, value: uploads.percentage)
    }
}
