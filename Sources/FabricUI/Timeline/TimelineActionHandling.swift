package import AppKit
package import FabricPresentation
package import FabricCore
package import FabricTextLayout

/// Where the timeline sends what the user asks a row for (ES 1.8.5): reply, react, edit and the other row actions go
/// to the composer, the reaction picker and sheets; links and pills open through navigation.
///
/// The timeline itself handles only loading a gap's history. The app's composition root implements this over the
/// focus coordinator and the composer (W11.3); tests record the calls, which is how the audit checks that performing
/// Reply through accessibility reaches the reply composer.
package protocol TimelineActionHandling: AnyObject {
    /// Performs `action` on `item` of `timeline`.
    func perform(_ action: TimelineRowAction, on item: TimelineItem, in timeline: TimelineKey)
    /// Opens a link, pill or disclosure activated in `timeline`.
    func open(_ target: RegionTarget, in timeline: TimelineKey)
    /// An interaction of a row's reactions, replies bar or reply context on `item` of `timeline`, with the control it
    /// came from to anchor a popover to (DESIGN.md C49 to C54).
    func interact(_ interaction: RowInteraction, on item: TimelineItem, in timeline: TimelineKey, anchor: NSView?)
    /// Opens `item` of `timeline` in its viewer when it is media (a double click, or Space on the selected message).
    func openRow(_ item: TimelineItem, in timeline: TimelineKey)
    /// Marks the conversation of `timeline` read: the bar's Mark as Read, Escape in the transcript (R10).
    func markRead(_ timeline: TimelineKey)
    /// The item that turns the account's notifications for the replies of the thread `root` of `timeline` off or on,
    /// read from its choice; nil when the handler keeps no such choice or it cannot be read.
    func repliesNotificationItem(root: EventId, in timeline: TimelineKey) async -> NSMenuItem?
}

extension TimelineActionHandling {
    /// A handler that opens no media ignores it.
    package func openRow(_ item: TimelineItem, in timeline: TimelineKey) {}

    /// A handler that marks nothing read ignores it.
    package func markRead(_ timeline: TimelineKey) {}

    /// A handler that keeps no thread's notification choice offers none.
    package func repliesNotificationItem(root: EventId, in timeline: TimelineKey) async -> NSMenuItem? { nil }
}
