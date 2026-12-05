package import AppKit

/// The C54 thread card's rows, as Slack's thread pane spaces them.
nonisolated package enum ThreadCardTokens {
    /// The timeline's top inset in the card: Slack's thread pane pads its root more above its avatar than a message's
    /// row does; the root's hover fill takes it in.
    package static let rowsTop: CGFloat = 12
    /// The message box to the card's sides: on the messages' 16 pt gutter, its edges under the avatars, as Slack's thread
    /// pane sets its message input (`c-wysiwyg_container`, the reference Slack 2026-12-05), where the conversation's sits
    /// 20 pt in.
    package static let composerInset: CGFloat = 16
    /// The hover bar's least distance under the card's rows' top, as Slack's bar over its thread's root.
    package static let hoverBarTop: CGFloat = 4
    /// The space between the last reply and the message box: Slack's reply container's top margin.
    package static let composerGap: CGFloat = 12
}
