package import FabricCore
package import FabricE2EE
package import FabricStore
package import FabricSync
internal import FabricAPI
internal import FabricJSON
internal import FabricRichText
package import Foundation
internal import Observation

/// One room's (or thread's) timeline as the table shows it (ES 1.8.5): a bounded window of rows with their diff,
/// the outgoing echoes after the live end, the stream freshness, and the history demands the view expresses.
///
/// The window holds at most 400 rows, read in pages of 100 (DC 7.8): scrolling up first grows the window at the
/// live end, then moves it, so far rows leave memory without leaving the store (timeline mode 13, C77). A gap at the
/// top asks DC's pagination controller for history, one request at a time; the page arrives as a commit and the
/// window updates through the per-frame pipeline like any other change. Echoes come from the outgoing repository and
/// render after the live end, keeping their transaction identity until the placed event replaces them (DC 7.7); an
/// uploading echo's phase is live, the bytes its row records plus what the process's transfer board counts of its files
/// (`UploadProgressSource`, `LiveUploadCounts`; ES 1.3.8, CR-W13-162), followed only while it uploads. A
/// reply whose target the store lacks quotes a placeholder, and the model asks the account's `EventLoader` for the
/// target through `MissingEventFetches` (DC 8.6, 8.8), in the background and again at the best-effort backoff (2 s
/// doubling, capped at 600 s) while a fetch could not be answered and the rows still quote it, so a quiet conversation's
/// quote is not left missing; the fetched event arrives as a commit and the quote resolves at the next frame, as does a
/// remembered `notFound` or `forbidden`. A window focused on an event (a permalink, a search result)
/// reads the event's own sequence, `main` or an island; an event the store has not placed is asked for once through
/// `PaginationDemand.focus`, whose `/context` island arrives as a commit (DC 7.5). The outcome is the model's
/// `focus` state: placed (an edit's original when the link named an edit, which the window then centres), not
/// found, forbidden, unavailable (asked once more, automatically, when connectivity returns, and by `retryFocus()`),
/// or waiting while another process owns the account (asked once more as soon as this process owns it). A jump to
/// date (`focus(at:direction:)`, DC 9.9) resolves through `PaginationDemand.focusDate` and centres the message DC
/// names, its outcome the `dateJump` state; it is offered only where the account may use it and the server
/// advertises v1.6 (owner decision 15). A thread view whose thread has no stored order asks DC once to seed and
/// fill it (`PaginationDemand.threadStart`, DC 8.5 "First open"), with no action of the user's beyond opening it.
///
/// ```swift
/// let timeline = TimelineModel(context: context, room: room, thread: .main)
/// timeline.loadOlder()      // the view's top came within 1.5 screens of the window's top
/// table.apply(timeline.content)
/// ```
package final class TimelineModel: Observable {
    /// How many rows a visible-gap demand asks DC to add.
    package static let pageTarget = 30

    /// The account.
    package let account: AccountKey
    /// The room.
    package let room: RoomId
    /// The main timeline or a thread.
    package let thread: ThreadSelection
    /// What the account may do, which decides the actions each row offers (ES 1.4.7).
    package let capabilities: LiveCapabilities
    /// What the account may do in the room under its power rules (DC 9.7), which decides the actions that redact,
    /// send or moderate (owner decision 15).
    package let roomCapabilities: RoomCapabilitiesModel
    /// The account's answer to whether Forward… has a conversation to send to (`TimelineContext.forwarding`); none where
    /// the context follows none.
    private let forwarding: ForwardReachModel?
    /// Who has read a message, read when its More actions menu opens (owner 2026-11-08: Seen by); never a value the rows
    /// observe, so receipts never lay rows out again (PERF-15).
    private let seenBy: MessageReadersReading
    /// Who voted in the timeline's polls, read when Poll Details opens.
    private let pollDetailsReading: PollDetailsReading
    /// The account store's change feed, which an open Seen by sheet follows the room's read positions through.
    private let feed: ChangeFeed
    /// Who reacted to a message, for its reactions list.
    private let reactionsList: ReactionsListReading
