package import AppKit

/// The C54 thread card's rows, as Slack's thread pane spaces them.
nonisolated package enum ThreadCardTokens {
    /// The clear band between the header and the rows: Slack's thread pane gives its root 20 pt above its avatar where
    /// a message has the row's 8.
    package static let rowsTop: CGFloat = 12
    /// The message box to the card's sides: on the messages' 16 pt gutter, its edges under the avatars, as Slack's thread
    /// pane sets its message input (`c-wysiwyg_container`, the reference Slack 2026-12-05), where the conversation's sits
    /// 20 pt in.
    package static let composerInset: CGFloat = 16
}
