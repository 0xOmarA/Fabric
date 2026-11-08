package import FabricMedia
package import FabricPresentation
internal import FabricProtocol
package import AppKit

/// The geometry of timeline rows (ES 1.8.5): every row's height follows from its kind and, for text rows, the
/// measured text height, so the table's `heightOfRow` is arithmetic over a cache lookup and the cell frames its
/// subviews by hand with the same numbers.
///
/// Receipt avatars occupy a fixed trailing area and typing lives in a fixed row outside the table, so neither ever
/// changes a message row's height (PERF-15).
nonisolated package enum TimelineRowMetrics {
    /// Space from the row's leading edge to its content.
    package static let leadingInset: CGFloat = 16
    /// The fixed trailing area that receipt avatars use.
    package static let receiptArea: CGFloat = 44
    /// Space above and below a row's content.
    package static let verticalPadding: CGFloat = 6
    /// The sender and time line.
    package static let headerHeight: CGFloat = 18
    /// A one-line row: state changes, placeholders, calls, collapsed runs.
    package static let compactHeight: CGFloat = 26
    /// The top of a one-line row's line.
    package static let compactLineTop: CGFloat = 4
    /// A gap row with its button.
    package static let gapHeight: CGFloat = 40
    /// A day separator.
    package static let daySeparatorHeight: CGFloat = 30
    /// The read marker.
    package static let readMarkerHeight: CGFloat = 16
    /// The narrowest text column, so a very narrow window still lays out.
    package static let narrowestText: CGFloat = 40

    /// The width of a row's text column in a table of `width`.
    package static func textWidth(inTableOf width: CGFloat) -> CGFloat {
        max(width - leadingInset - receiptArea, narrowestText)
    }

    /// The kind of `item`'s row, which decides its cell and its height rule.
    package static func kind(of item: TimelineItem) -> TimelineRowKind {
        switch item.content {
        case .message: .message
        case .outgoing: .echo
        case .media(let media): .media(MediaReservation.box(for: media.media.info?.size ?? .absent))
        case .gap: .gap
        case .daySeparator: .daySeparator
        case .readMarker: .readMarker
        case .location, .call, .verificationRequest, .poll, .stateChange, .collapsedRun, .redacted, .awaitingDecryption, .undecryptable,
            .unsupported, .boundary:
            .compact
        }
    }

    /// Whether `item`'s row draws its reply context and quote, reaction pills and replies bar (DESIGN.md C49, C52, C53):
    /// messages and media, and the one-line rows that may answer, be reacted to or root a thread: locations and polls
    /// (C52: replies of every content kind carry the context and quote), and a removed message, whose removal row keeps a
    /// root's replies bar (3.9, "Root removed").
    package static func drawsInteractions(_ item: TimelineItem) -> Bool {
        switch item.content {
        case .message, .media, .location, .poll, .redacted: true
        case .outgoing, .call, .verificationRequest, .stateChange, .collapsedRun, .awaitingDecryption, .undecryptable, .unsupported, .gap,
            .boundary, .daySeparator, .readMarker:
            false
        }
    }

    /// The height of `item`'s row whose text, if it carries any, is `textHeight` tall in a text column `textWidth`
    /// wide: a rich reply's quote, the reaction pills (wrapping in the column) and the replies bar add their lines
    /// (`RowInteractionsLayout`, DESIGN.md C49, C52, C53).
    package static func height(of item: TimelineItem, textHeight: Double, textWidth: CGFloat) -> CGFloat {
        switch kind(of: item) {
        case .message:
            return verticalPadding * 2 + headerHeight + CGFloat(textHeight) + interactions(of: item, textWidth: textWidth)
        case .echo:
            return verticalPadding * 2 + headerHeight + CGFloat(textHeight)
        case .media(let box):
            return verticalPadding * 2 + headerHeight + CGFloat(box.height) + interactions(of: item, textWidth: textWidth)
        case .compact: return compactHeight + (drawsInteractions(item) ? interactions(of: item, textWidth: textWidth) : 0)
        case .gap: return gapHeight
        case .daySeparator: return daySeparatorHeight
        case .readMarker: return readMarkerHeight
        }
    }

    /// The height of a message or media row's reply quote, reaction line and replies bar.
    private static func interactions(of item: TimelineItem, textWidth: CGFloat) -> CGFloat {
        guard let header = TimelineRowHeader.header(of: item.content) else {
            return 0
        }
        return RowInteractionsLayout.quoteHeight(of: item.content.reply) + RowInteractionsLayout.footerHeight(of: header, textWidth: textWidth)
    }
}

/// The cell kinds of the timeline: rows of one kind share a reusable cell.
nonisolated package enum TimelineRowKind: Hashable {
    /// A text, notice, emote or server notice with its header.
    case message
    /// The user's own message on its way.
    case echo
    /// An image, video, audio clip, file or sticker with the box it reserves.
    case media(DisplayBox)
    /// A one-line row.
    case compact
    /// A gap with its fill state.
    case gap
    /// A day separator.
    case daySeparator
    /// The read marker.
    case readMarker

    /// The reuse identifier of the kind's cell.
    package var reuseIdentifier: NSUserInterfaceItemIdentifier {
        switch self {
        case .message: NSUserInterfaceItemIdentifier("timeline.message")
        case .echo: NSUserInterfaceItemIdentifier("timeline.echo")
        case .media: NSUserInterfaceItemIdentifier("timeline.media")
        case .compact: NSUserInterfaceItemIdentifier("timeline.compact")
        case .gap: NSUserInterfaceItemIdentifier("timeline.gap")
        case .daySeparator: NSUserInterfaceItemIdentifier("timeline.day")
        case .readMarker: NSUserInterfaceItemIdentifier("timeline.readMarker")
        }
    }
}
