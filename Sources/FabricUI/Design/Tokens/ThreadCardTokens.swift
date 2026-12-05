package import AppKit

/// The C54 thread card's rows, as Slack's thread pane spaces them.
nonisolated package enum ThreadCardTokens {
    /// The clear band between the header and the rows: Slack's thread pane gives its root 20 pt above its avatar where
    /// a message has the row's 8.
    package static let rowsTop: CGFloat = 12
}
