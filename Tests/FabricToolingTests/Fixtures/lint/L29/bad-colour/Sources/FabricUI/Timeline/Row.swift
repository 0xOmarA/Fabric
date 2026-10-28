import AppKit

/// A row that colours its text itself.
final class Row {
    /// The label.
    let label = NSTextField()

    /// Colours the label.
    func colour() {
        label.textColor = .secondaryLabelColor
    }
}
