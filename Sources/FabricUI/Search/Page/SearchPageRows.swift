package import AppKit
package import FabricCore
internal import FabricPresentation
internal import FabricTextLayout
internal import FabricSync
internal import FabricAPI

/// What the results page draws a message with so that it looks as it does in its conversation (the owner's report of
/// 2026-11-18): the window's text layout, its media interest and the people's pictures, as the Pins tab's rows hold
/// them (`PinsTabRows`). Each result's message is drawn by the timeline's own row view (`TimelineRowView`, C40): its
/// sender's picture by the timeline's rule, mention pills, links that open as links, code, emoji and formatting.
package struct SearchPageRows {
    /// The account searched.
    package let account: AccountKey
    /// The window's text layout.
    package let textLayout: TimelineTextLayout
    /// The pictures of the rows' media.
    package let media: TimelineMediaInterest
    /// The people's pictures.
    package let people: TimelinePeoplePhotos?
    /// The locale the rows are written in.
    package let locale: Locale

    /// Rows of `account` through these parts.
    package init(account: AccountKey, textLayout: TimelineTextLayout, media: TimelineMediaInterest, people: TimelinePeoplePhotos?, locale: Locale) {
        self.account = account
        self.textLayout = textLayout
        self.media = media
        self.people = people
        self.locale = locale
    }

    /// The timeline a result of `room` belongs to: its conversation's main timeline, where its links and pills open.
    package func timeline(of room: RoomId) -> TimelineKey {
        TimelineKey(account: account, room: room, thread: .main)
    }

    /// The room of the one bucket of the window's text caches that every result's text is kept in: a name no server
    /// gives (`.invalid` is reserved), so no conversation shares it.
    private static let bucketRoom = try? RoomId("!search-results:fabric.invalid")

    /// Where a result of `room` is kept in the window's text caches: one bucket for every result. The caches keep the
    /// lines of five conversations and the heights of ten, so the results of more conversations, kept per
    /// conversation, pushed each other out, and the page typeset them again and redrew itself without end (the owner's
    /// report of 2026-11-22). A result's layout key names its event, so one bucket keeps them apart.
    package func layoutTimeline(of room: RoomId) -> TimelineKey {
        Self.bucketRoom.map { TimelineKey(account: account, room: $0, thread: .main) } ?? timeline(of: room)
    }

    /// The context the rows are drawn in: no history request, the transcript's names and locale.
    var context: TimelineRowContext {
        TimelineRowContext(backward: .idle, freshness: .neverLoaded, names: textLayout.mentionNames, locale: locale)
    }
}

/// The handler of one result's row: a link or pill opens through the window in its conversation, as in the transcript;
/// everything a row could do to a message in place (react, reply, its menu) is the conversation's, opened from the
/// result, so here it does nothing.
final class SearchPageRowHandler: TimelineRowHandling {
    /// The conversation's timeline.
    let timeline: TimelineKey
    /// Opens a link or pill.
    let opens: (RegionTarget, TimelineKey) -> Void
    /// Told a picture of the row's media should load again.
    let retry: (TimelineItem) -> Void

    /// A handler of a row of `timeline`.
    init(timeline: TimelineKey, opens: @escaping (RegionTarget, TimelineKey) -> Void, retry: @escaping (TimelineItem) -> Void) {
        self.timeline = timeline
        self.opens = opens
        self.retry = retry
    }

    /// A link or pill opens as it does in the conversation.
    func open(_ target: RegionTarget) {
        opens(target, timeline)
    }

    /// A picture that failed loads again.
    func retryMedia(of item: TimelineItem) {
        retry(item)
    }

    /// Nothing is done to a message in place from a result.
    func perform(_ action: TimelineRowAction, on item: TimelineItem) {}

    /// A preview opens from the conversation.
    func openPreview(_ url: PreviewURL, on item: TimelineItem) {}

    /// A preview is hidden from the conversation.
    func hidePreview(_ url: PreviewURL, on item: TimelineItem) {}

    /// The page reads its cards to VoiceOver itself.
    func accessibilityFocusChanged(_ row: TimelineRowID, focus: RowFocus) {}

    /// Reactions and replies are the conversation's.
    func interact(_ interaction: RowInteraction, on item: TimelineItem, anchor: NSView?) {}

    /// The card shows the hover.
    func hoverChanged(_ row: TimelineRowView, hovering: Bool) {}

    /// A result has no receipts.
    func addReceipts(to menu: NSMenu, for item: TimelineItem) {}

    /// A result has no message menu of its own.
    func openMessageMenu(of row: TimelineRowView, at point: NSPoint) -> Bool {
        false
    }

    /// The card follows the pointer.
    func pointerEntered(_ row: TimelineRowView, at point: CGPoint) {}

    /// The card follows the pointer.
    func pointerLeft(_ row: TimelineRowView, at point: CGPoint) {}

    /// The card follows the pointer.
    func pointerMoved(in row: TimelineRowView, to point: CGPoint) {}
}
