package import AppKit

/// The display-only recovery key card measurements of DESIGN 3.14.11.
nonisolated package enum RecoveryKeyCardMetrics {
    /// Padding between the grouped key and its card.
    package static let inset: CGFloat = 16
    /// The continuous corner.
    package static let radius: CGFloat = 12
    /// The measured inside edge.
    package static let edge: CGFloat = 1
    /// The fixed-width type size.
    package static let typeSize: CGFloat = 16
    /// Clearance below the card before its copy and save actions.
    package static let actionClearance: CGFloat = 16
    /// Four already-formatted groups occupy each line.
    private static let groupsPerLine = 4

    /// Groups the text that the card draws.
    package static func display(_ key: String) -> String {
        let groups = key.split(whereSeparator: \.isWhitespace)
        return stride(from: 0, to: groups.count, by: groupsPerLine).map { start in
            groups[start..<min(groups.count, start + groupsPerLine)].joined(separator: " ")
        }.joined(separator: "\n")
    }
}

