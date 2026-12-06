internal import AppKit

/// The C54 thread panel's header: its close glyph and the spacing of its two buttons, as Slack's thread pane header
/// (`p-flexpane_header--smaller`) spaces them.
nonisolated enum ThreadHeaderTokens {
    /// The 16 pt xmark shares the conversation's header glyph weight.
    static let closeGlyph: CGFloat = 16
    /// The thread header's xmark: 18 pt, whose ink is the 14 pt of Slack's 20 pt close icon.
    static let threadCloseGlyph: CGFloat = 18
    /// The title's leading inset: Slack's thread pane header pads its start 16 pt (`p-flexpane_header`, the reference
    /// Slack 2026-12-05), where the conversation's header pads it 18.
    static let leading: CGFloat = 16
    /// Close's trailing inset: Slack's header pads its end 12 pt.
    static let trailing: CGFloat = 12
    /// The back chevron of the full-pane thread, Slack's thin one.
    static let backGlyph: CGFloat = 20
    /// The gap between ⋮ and close: Slack's 4 pt.
    static let buttonGap: CGFloat = 4
    /// The title row's height, Slack's `p-flexpane_header`, with no rule under it.
    static let height: CGFloat = 49
}
