package import FabricCore
package import FabricPresentation
package import FabricRichText
internal import FabricStrings
internal import FabricSync
package import FabricTextLayout
internal import Foundation
internal import SwiftUI

/// The text of timeline rows, measured and typeset off the main actor and cached on it (ES 1.7.8, 1.8.5).
///
/// Message rows and echo rows carry text; every other row has a fixed height. A row's height is measured before the
/// row is inserted, so `heightOfRow` is a cache lookup; its Core Text lines are typeset when the row is about to be
/// drawn and kept in the prepared-text cache of the five most recent rooms. Both caches are keyed by
/// `LayoutKey` (identity, content revision, width, style, open `details`, search words), so an edit, a late decryption or a width
/// change can never reuse a stale layout.
///
/// Its work is counted on `meter` (ES 1.10, ES-B2 to B4): the rows it measures and typesets, and the Core Text work the
/// engine does for them, so a test checks a room switch or a scroll by its layout work; production counts nothing.
///
/// ```swift
/// let missing = layout.unmeasured(rows, in: timeline, width: width)
/// await layout.measure(missing, in: timeline, width: width)
/// let height = layout.textHeight(of: item, in: timeline, width: width)
/// ```
///
/// Its `style` is observable: every timeline that reads it under observation (the conversation's and the thread
/// card's share one layout) lays its rows out again when the text size or the appearance changes.
@Observable
package final class TimelineTextLayout {
    /// Measured heights of the ten most recent rooms.
    private let heights: HeightCache
    /// Prepared lines of the five most recent rooms.
    private let prepared: PreparedTextCache
    /// The current rows' attributed text, shared by successive widths during live resize.
    @ObservationIgnored private var resizeSources: [ResizeKey: TextLayoutEngine.ReflowSource] = [:]

    private struct ResizeKey: Hashable {
        let timeline: TimelineKey
        let row: LayoutKey

        init(timeline: TimelineKey, row: LayoutKey) {
            self.timeline = timeline
            self.row = LayoutKey(item: row.item, revision: row.revision, width: .narrowest, style: row.style, details: row.details,
                                 highlightedWords: row.highlightedWords, alignmentDirection: row.alignmentDirection, edited: row.edited)
        }
    }

    /// The names pills show, which the timelines teach as conversations show.
    package let names: TimelineMentionNames
    /// The text size and appearance.
    package private(set) var style: StyleSheet
    /// Where its layout work is counted.
    private let meter: any LayoutWorkMeter
    /// The leading edge shared by the message and sender.
    private let alignmentDirection: TextDirection?
    /// The `details` blocks the reader opened, by message: every other block shows only its summary (ES 1.7.2). Both
    /// timelines sharing this layout show a message's blocks as opened in either. Not observed: opening a block lays out
    /// its own row again, never every row.
    @ObservationIgnored private var openDetails: [TimelineItemID: Set<DetailsID>] = [:]

    /// A layout over the shared caches, styled by `style`, counting its work on `meter` (nothing in production).
    package init(
        heights: HeightCache, prepared: PreparedTextCache, names: TimelineMentionNames = TimelineMentionNames(), style: StyleSheet,
        meter: any LayoutWorkMeter = UnmeteredLayout(), alignmentDirection: TextDirection? = nil
    ) {
        self.heights = heights
        self.prepared = prepared
        self.names = names
        self.style = style
        self.meter = meter
        self.alignmentDirection = alignmentDirection
    }

    /// The name lookup pills and accessibility labels use.
    package var mentionNames: any MentionNameLookup {
        names
    }

    /// Switches to another text size or appearance; cached layouts of the old style stay keyed by it and are never
    /// used for the new one.
    package func restyle(_ style: StyleSheet) {
        self.style = style
    }

    /// Opens the `details` block `id` of message `item` when it is closed, closes it when it is open; the message's
    /// layout key changes with it, so its row is measured and typeset again and no stale layout is reused.
    func toggle(_ id: DetailsID, of item: TimelineItemID) {
        var open = openDetails[item] ?? []
        if open.remove(id) == nil {
            open.insert(id)
        }
        openDetails[item] = open.isEmpty ? nil : open
    }

    /// Which `details` blocks of message `item` show their body.
    private func details(of item: TimelineItemID) -> DetailsDisclosure {
        openDetails[item].map(DetailsDisclosure.expanded) ?? .allCollapsed
    }

    /// The text of a row that carries any: a message, its outgoing echo or a room change's sentence; nil for
    /// every other row, for a file's echo, whose chip names the file as the placed row's card will, and for a picture's
    /// echo while it is on its way.
    package func textRow(for item: TimelineItem, width: LayoutWidth, highlighting words: [String] = []) -> TextRow? {
        let document: RichDocument
        let identity: TimelineItemID
        switch (item.id, item.content) {
        case (.item(let id), .message(let message)):
            identity = id
            document = message.style == .emote ? TimelineText.emote(message.document, sender: TimelineText.sender(message.header.senderLabel)) : message.document
        case (.item(let id), .outgoing(let echo)):
            if let act = echo.heldAct {
                // A held room act: what the person did, as the row's text.
                identity = id
                document = RichContent.document(plainBody: HeldActWords.text(of: act))
                break
            }
            // A picture on its way shows "Sending…" where its name will be (`SendingState.filesCaption`).
            guard let body = echo.body, echo.media != .file, SendingState.filesCaption(of: echo) == nil else {
                return nil
            }
            identity = id
            let original = echo.document ?? RichContent.document(plainBody: body.revealForDisplay())
            if echo.style == .emote {
                let sender = item.placement.ownSender.map { TimelineText.sender($0.label) } ?? TimelineText.you
                document = TimelineText.emote(original, sender: sender)
            } else {
                document = original
            }
        case (.item(let id), .stateChange(let change)):
            // A room change's sentence wraps as a message does under its actor's name row (Slack's `messages/034`).
            identity = id
            document = RichContent.document(plainBody: StateChangePredicate.text(of: change))
        default:
            return nil
        }
        let rowStyle = style.forBodyRole(item.transcriptBodyRole)
        let mark = Self.editedMark(of: item, style: rowStyle)
        let key = LayoutKey(
            item: identity, revision: ContentRevision(document, pills: pillTexts(of: item.content)), width: width, style: rowStyle.revision,
            details: details(of: identity), highlightedWords: words, alignmentDirection: alignmentDirection, edited: mark != nil)
        return TextRow(row: item.id, key: key, document: document, style: rowStyle, mark: mark)
    }

    /// "(edited)" after the last word of a message whose content an edit replaced (C-405, DESIGN C61), at the
    /// `editedMark` size relative to the body's; nil for any other row.
    static func editedMark(of item: TimelineItem, style: StyleSheet) -> TrailingTextMark? {
        guard case .message(let message) = item.content, message.header.edit == .edited else {
            return nil
        }
        let share = Double(TextRole.editedMark.style.pointSize() / TextRole.messageBody.style.pointSize())
        return TrailingTextMark(text: L10n.timelineEdited(), pointSize: (style.textSize.points * share * 2).rounded() / 2)
    }

    /// What the person and room pills read now (`names`), in the order they appear, so a name learned late lays the row
    /// out again.
    private func pillTexts(of content: TimelineItemContent) -> [String] {
        Self.pillNames(of: content).map { named in
            let target: MentionTarget =
                switch named {
                case .person(let user): .user(user)
                case .room(let room): .room(room, via: [])
                }
            return if case .known(let name) = names.name(for: target) { name.revealForDisplay() } else { "" }
        }
    }

    /// The people and rooms named by pills in a message or its local echo, people first, each in order of appearance.
    package static func pillNames(of content: TimelineItemContent) -> [PillName] {
        let document: RichDocument? =
            switch content {
            case .message(let message): message.document
            case .outgoing(let echo): echo.document
            default: nil
            }
        guard let document else {
            return []
        }
        return MentionExtractor.mentions(in: document).users.map(PillName.person) + MentionExtractor.rooms(in: document).map(PillName.room)
    }

    /// The people named by pills in a message or its local echo, in order of appearance.
    package static func pillUsers(of content: TimelineItemContent) -> [UserId] {
        switch content {
        case .message(let message): MentionExtractor.mentions(in: message.document).users
        case .outgoing(let echo): echo.document.map { MentionExtractor.mentions(in: $0).users } ?? []
        default: []
        }
    }

    /// The text height of `item` at `width` when it is measured; nil when it carries no text or is not measured yet.
    package func textHeight(of item: TimelineItem, in timeline: TimelineKey, width: LayoutWidth, highlighting words: [String] = []) -> Double? {
        guard let row = textRow(for: item, width: width, highlighting: words) else {
            return nil
        }
        return heights.measurement(for: row.key, in: timeline)?.height
    }

    /// The text rows of `items` whose height is not cached at `width`.
    package func unmeasured(
        _ items: [TimelineItem], in timeline: TimelineKey, width: LayoutWidth, highlighting words: (TimelineItem) -> [String] = { _ in [] }
    ) -> [TextRow] {
        items.compactMap { item in
            guard let row = textRow(for: item, width: width, highlighting: words(item)), heights.measurement(for: row.key, in: timeline) == nil else {
                return nil
            }
            return row
        }
    }

    /// Measures `rows` in one parallel batch off the main actor and caches the heights.
    package func measure(_ rows: [TextRow], in timeline: TimelineKey) async {
        guard !rows.isEmpty else {
            return
        }
        let requests = rows.map(request(for:))
        let measured = await TextLayoutEngine.measure(requests, meter: meter)
        guard !Task.isCancelled else { return }
        for (row, measurement) in zip(rows, measured) {
            meter.record(.rowMeasured)
            heights.store(measurement, for: row.key, in: timeline)
        }
    }

    /// Measures one row now, on the caller's actor: the visible rows during a live resize, where waiting for an
    /// off-main batch would let the rows overlap (ES 1.8.5, about 2 ms for the visible rows).
    package func measureNow(_ row: TextRow, in timeline: TimelineKey) -> Double {
        let measurement = TextLayoutEngine.measurement(of: request(for: row), meter: meter)
        meter.record(.rowMeasuredOnMainActor)
        heights.store(measurement, for: row.key, in: timeline)
        return measurement.height
    }

    /// Typesets one row now, on the caller's actor, and caches its lines and height: the visible rows during a live
    /// resize, which draw the lines of the column's width at every frame rather than the lines of the width the resize
    /// started from (the owner's report of 2026-11-17).
    package func prepareNow(_ row: TextRow, in timeline: TimelineKey) -> Double {
        prepareTextNow(row, in: timeline).measurement.height
    }

    func prepareTextNow(_ row: TextRow, in timeline: TimelineKey) -> PreparedText {
        // Typeset at this width already (earlier in the same resize, or by the off-main job): taken as it is.
        if let text = prepared.text(for: row.key, in: timeline) {
            heights.store(text.measurement, for: row.key, in: timeline)
            return text
        }
        let key = ResizeKey(timeline: timeline, row: row.key)
        if resizeSources[key] == nil && resizeSources.count >= 96 {
            resizeSources.removeAll(keepingCapacity: true)
        }
        let text = TextLayoutEngine.preparedText(for: request(for: row), reusing: &resizeSources[key], meter: meter)
        meter.record(.rowMeasuredOnMainActor)
        prepared.store(text, for: row.key, in: timeline)
        heights.store(text.measurement, for: row.key, in: timeline)
        return text
    }

    /// `item`'s text at `width` from UTF-16 offset `start` (a line's start in its prepared text) on, typeset now with
    /// "…" in front for what is left out above: a search result folded around its match (LEAD-1). Not cached: a card
    /// asks for it once as it is placed. Nil for a row with no text. `reshape` changes the document first, as a folded
    /// result joins its fragments (`SearchFragments`), and a nil `start` typesets all of it.
    package func excerpt(
        of item: TimelineItem, width: LayoutWidth, highlighting words: [String], from start: Int?, reshape: (RichDocument) -> RichDocument = { $0 }
    ) -> PreparedText? {
        guard let whole = textRow(for: item, width: width, highlighting: words) else {
            return nil
        }
        let row = TextRow(row: whole.row, key: whole.key, document: reshape(whole.document), style: whole.style, mark: whole.mark)
        var request = request(for: row)
        request.excerptStart = start
        return TextLayoutEngine.preparedText(for: request, meter: meter)
    }

    /// The typeset lines of `item` at `width`, when prepared.
    package func preparedText(
        of item: TimelineItem, in timeline: TimelineKey, width: LayoutWidth, highlighting words: [String] = []
    ) -> PreparedText? {
        guard let row = textRow(for: item, width: width, highlighting: words) else {
            return nil
        }
        return prepared.text(for: row.key, in: timeline)
    }

    /// The text rows of `items` whose lines are not prepared at `width`.
    package func unprepared(
        _ items: [TimelineItem], in timeline: TimelineKey, width: LayoutWidth, highlighting words: (TimelineItem) -> [String] = { _ in [] }
    ) -> [TextRow] {
        items.compactMap { item in
            guard let row = textRow(for: item, width: width, highlighting: words(item)), prepared.text(for: row.key, in: timeline) == nil else {
                return nil
            }
            return row
        }
    }

    /// Typesets `rows` off the main actor and caches the lines and their heights.
    package func prepare(_ rows: [TextRow], in timeline: TimelineKey) async {
        guard !rows.isEmpty else {
            return
        }
        let requests = rows.map(request(for:))
        let texts = await TextLayoutEngine.prepare(requests, meter: meter)
        guard !Task.isCancelled else { return }
        for (row, text) in zip(rows, texts) {
            meter.record(.rowPrepared)
            prepared.store(text, for: row.key, in: timeline)
            heights.store(text.measurement, for: row.key, in: timeline)
        }
    }

    /// The layout request of a row.
    private func request(for row: TextRow) -> LayoutRequest {
        let query = row.key.highlightedWords.joined(separator: " ")
        let highlights: (@Sendable (String) -> [Range<Int>])?
        if query.isEmpty {
            highlights = nil
        } else {
            highlights = { text in
                SearchSuggestionRules.matchedRanges(in: text, query: query).map { range in
                    let span = NSRange(range, in: text)
                    return span.location..<(span.location + span.length)
                }
            }
        }
        return LayoutRequest(
            document: row.document, width: row.key.width, style: row.style, names: names, details: row.key.details, searchHighlights: highlights,
            trailingMark: row.mark, alignmentDirection: row.key.alignmentDirection)
    }
}

/// A row's text with its cache key.
nonisolated package struct TextRow: Sendable {
    /// The row.
    package let row: TimelineRowID
    /// Its layout key.
    package let key: LayoutKey
    /// The document laid out.
    package let document: RichDocument
    /// The style whose revision is in the key.
    package let style: StyleSheet
    /// The quiet mark after the last word ("(edited)"), if any.
    package var mark: TrailingTextMark? = nil
}

/// What a pill names whose words come from the names this Mac knows: a person or a room.
package enum PillName: Sendable, Hashable {
    /// A person's pill.
    case person(UserId)
    /// A room's pill, or a message pill's conversation.
    case room(RoomOrAlias)
}
