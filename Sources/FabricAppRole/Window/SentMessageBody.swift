internal import FabricCore
internal import FabricPresentation
internal import FabricRichText
internal import FabricTextLayout
internal import FabricUI
internal import Foundation

/// Sent is a reading surface. Use the conversation's document, typography and edited mark,
/// with disclosures closed independently of the last conversation the user visited.
final class SentMessageBody: Equatable {
    let document: RichDocument
    let style: StyleSheet
    let mark: TrailingTextMark?
    let direction: TextDirection?
    let names: TimelineMentionNames
    let spoken: String

    init(document: RichDocument, layout: TimelineTextLayout, row: TextRow? = nil) {
        self.document = document
        style = row?.style ?? layout.style
        mark = row?.mark
        direction = row?.key.alignmentDirection
        names = layout.names
        let text = PlainProjection.text(
            of: document, for: .accessibility(TimelineRowDescription.vocabulary), names: layout.names,
            maths: .asDrawn(DrawnMaths()), collapsingDetails: true)
        spoken = [text.revealForDisplay(), row?.mark?.text].compactMap { $0 }.joined(separator: " ")
    }

    nonisolated static func == (lhs: SentMessageBody, rhs: SentMessageBody) -> Bool {
        lhs.document == rhs.document && lhs.style == rhs.style && lhs.direction == rhs.direction
            && lhs.mark == rhs.mark && lhs.spoken == rhs.spoken
    }

    /// Keep only the last measurement. The row view owns the shaped lines while visible.
    private var measured: (width: LayoutWidth, height: CGFloat)?
    private weak var visible: PreparedText?

    private func request(_ width: LayoutWidth) -> LayoutRequest {
        LayoutRequest(document: document, width: width, style: style, names: names, details: .allCollapsed,
                      trailingMark: mark, alignmentDirection: direction)
    }

    func height(at width: LayoutWidth) -> CGFloat {
        if let measured, measured.width == width { return measured.height }
        let height = ceil(TextLayoutEngine.measurement(of: request(width)).height)
        measured = (width, height)
        visible = nil
        return height
    }

    func lines(at width: LayoutWidth) -> PreparedText {
        if measured?.width == width, let visible { return visible }
        let text = TextLayoutEngine.preparedText(for: request(width))
        measured = (width, ceil(text.measurement.height))
        visible = text
        return text
    }
}
