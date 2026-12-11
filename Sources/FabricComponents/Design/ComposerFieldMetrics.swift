package import Foundation

/// The conversation composer's measured box and native editor insets (DESIGN 3.11.2, 3.11.3 and C55).
nonisolated package enum ComposerFieldMetrics {
    /// The visible corner radius of the field and inline editor.
    package static let radius: CGFloat = 12
    /// The outline drawn inside the field.
    package static let edge: CGFloat = 1
    /// The halo outside the outline when the editor receives keyboard focus.
    package static let halo: CGFloat = 4
    /// Leading and trailing space around the editor.
    package static let textInset: CGFloat = 13
    /// Text inset from the top when there are no context rows.
    package static let textTop: CGFloat = 9
    /// Text inset from the bottom of the last context row.
    package static let textUnderBand: CGFloat = 8
    /// Editor and placeholder line height.
    package static let lineHeight: CGFloat = 22.5
    /// AppKit's label inset on both sides of the placeholder.
    package static let placeholderInset: CGFloat = 2
    /// The box's bottom above the conversation's bottom, as Slack's message input above its pane's.
    package static let bottomInset: CGFloat = 24
    /// The box's bottom above the strip's bottom in a Threads card.
    package static let cardBottomInset: CGFloat = 20
    /// The gap from the transcript to the composer.
    package static let listGap: CGFloat = 10
    /// The typing and key hint strip height.
    package static let stripHeight: CGFloat = 16
    /// The strip ends at the card edge.
    package static let stripBottom: CGFloat = 0
    /// The last text line to the toolbar.
    package static let textAboveTools: CGFloat = 9
    /// The Return hint ends just before Send's trailing edge.
    package static let hintInsideSend: CGFloat = 0.5
    /// The Return hint baseline below the glass.
    package static let hintBaseline: CGFloat = 16.5
    /// The maximum share the editor grows to before scrolling.
    package static let capShare: CGFloat = 0.4
    /// The initial fitting height before a card supplies its bounds.
    package static let defaultCardHeight: CGFloat = 700
    /// The composer's initial fitting size.
    package static let initialSize = CGSize(width: 800, height: 100)
}

/// The inline editor's narrower footprint and small action row (DESIGN C61).
nonisolated package enum ComposerInlineMetrics {
    /// The gap before the action row under the editor's last line.
    package static let textBottom: CGFloat = 8
    /// The inline field's clearance from the conversation edge.
    package static let trailingMargin: CGFloat = 16
    /// The compact tool and action band, with the box's bottom edge.
    package static let toolRowHeight: CGFloat = 41
    /// The first icon's inset in the toolbar.
    package static let toolsLeading: CGFloat = 7
    /// The bottom and trailing clearance for Save.
    package static let buttonsInset: CGFloat = 7
    /// AppKit's Cancel and Save actions keep a fixed gap.
    package static let buttonSpacing: CGFloat = 8
    /// Initial size before the view receives its position beside the message.
    package static let initialSize = CGSize(width: 400, height: 120)
}
