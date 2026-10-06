package import AppKit
internal import FabricCore
package import FabricPresentation
internal import FabricStrings
internal import FabricSync

/// The short texts of a timeline row and where they sit (ES 1.8.5): the sender and time line, a one-line summary,
/// reactions and the thread summary, framed with `TimelineRowMetrics` so they line up with the row's height.
nonisolated package enum TimelineRowLines {
    /// The width the time takes at the end of the header line.
    package static let timeWidth: CGFloat = 72

    /// The lines of `item` in a row of `width` and `height`.
    package static func lines(for item: TimelineItem, width: CGFloat, height: CGFloat, context: TimelineRowContext) -> [RowLine] {
        let textWidth = TimelineRowMetrics.textWidth(inTableOf: width)
        let inset = TimelineRowMetrics.leadingInset
        switch TimelineRowMetrics.kind(of: item) {
        case .message, .media:
            guard let header = TimelineRowHeader.header(of: item.content) else {
                return []
            }
            return headerLines(sender: TimelineText.sender(header.senderLabel).revealForDisplay(), detail: header.time, textWidth: textWidth)
                + footerLines(header: header, rowHeight: height, textWidth: textWidth)
        case .echo:
            guard case .outgoing(let echo) = item.content else {
                return []
            }
            return headerLines(sender: L10n.timelineYou(), detail: phaseText(echo.phase), textWidth: textWidth)
        case .compact:
            let summary = TimelineText.summary(of: item.content, backward: context.backward, freshness: context.freshness)
            let time = TimelineRowHeader.header(of: item.content)?.time ?? ""
            let frame = NSRect(x: inset, y: 4, width: max(textWidth - timeWidth, 0), height: 18)
            return [
                RowLine(text: summary, frame: frame, style: .summary),
                RowLine(text: time, frame: NSRect(x: inset + textWidth - timeWidth, y: 4, width: timeWidth, height: 18), style: .secondary, alignment: .trailing),
            ]
        case .gap:
            let summary = TimelineText.summary(of: item.content, backward: context.backward, freshness: context.freshness)
            return [RowLine(text: summary, frame: NSRect(x: inset, y: 11, width: textWidth, height: 18), style: .separator, alignment: .center)]
        case .daySeparator:
            let summary = TimelineText.summary(of: item.content, backward: context.backward, freshness: context.freshness)
            return [RowLine(text: summary, frame: NSRect(x: inset, y: 7, width: textWidth, height: 16), style: .separator, alignment: .center)]
        case .readMarker:
            return [RowLine(text: L10n.timelineReadMarker(), frame: NSRect(x: inset, y: 1, width: textWidth, height: 14), style: .marker, alignment: .trailing)]
        }
    }

    /// The sender and its detail (time or send state) on the header line.
    private static func headerLines(sender: String, detail: String, textWidth: CGFloat) -> [RowLine] {
        let inset = TimelineRowMetrics.leadingInset
        let top = TimelineRowMetrics.verticalPadding
        let height = TimelineRowMetrics.headerHeight
        return [
            RowLine(text: sender, frame: NSRect(x: inset, y: top, width: max(textWidth - timeWidth, 0), height: height), style: .sender),
            RowLine(text: detail, frame: NSRect(x: inset + textWidth - timeWidth, y: top, width: timeWidth, height: height), style: .secondary, alignment: .trailing),
        ]
    }

    /// The reactions and thread lines below a message or media row's content.
    private static func footerLines(header: EventHeader, rowHeight: CGFloat, textWidth: CGFloat) -> [RowLine] {
        var lines: [RowLine] = []
        let inset = TimelineRowMetrics.leadingInset
        var cursor = rowHeight - TimelineRowMetrics.verticalPadding
        if case .root(let replies, _) = header.thread {
            cursor -= TimelineRowMetrics.threadHeight
            let count: Int64 =
                switch replies {
                case .exact(let value), .approximate(atLeast: let value): value
                }
            lines.append(
                RowLine(
                    text: L10n.a11yThreadReplies(count: Int(clamping: count)),
                    frame: NSRect(x: inset, y: cursor, width: textWidth, height: TimelineRowMetrics.threadHeight), style: .secondary))
        }
        if !header.reactions.isEmpty {
            cursor -= TimelineRowMetrics.reactionsHeight
            let text = header.reactions.map { "\($0.key) \($0.count)" }.joined(separator: "   ")
            lines.append(RowLine(text: text, frame: NSRect(x: inset, y: cursor, width: textWidth, height: TimelineRowMetrics.reactionsHeight), style: .secondary))
        }
        return lines
    }

    /// The send state an echo row shows.
    private static func phaseText(_ phase: OutgoingPhase) -> String {
        switch phase {
        case .queued, .waiting, .uploading, .sending: L10n.timelineSending()
        case .sent: L10n.timelineSent()
        case .blocked: L10n.timelineSendBlocked()
        case .failed: L10n.timelineSendFailed()
        }
    }
}
