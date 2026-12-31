package import FabricCore
package import FabricE2EE
package import FabricStore
package import FabricSync
internal import FabricWork
internal import FabricAPI
internal import FabricJSON
internal import FabricProtocol
internal import FabricRichText
package import Foundation
internal import Observation

/// One room's (or thread's) timeline as the table shows it (ES 1.8.5): a bounded window of rows,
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
    /// How many rows a visible-gap demand asks DC to add: about five screens of a tall window (25 rows a screen), so the
    /// page outlasts the 1.5 screens at which the list asks for more (the owner's report of 2026-11-22: 30 rows were
    /// used up within the next scroll, which asked again at once).
    package static let pageTarget = 150

    package let account: AccountKey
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
    /// The conversation intro's facts at the top of the main timeline's history (DESIGN 3.8.1); none in a thread.
    package let intro: TranscriptIntroModel?
    /// What the conversation says about the trust of the people in it, in the composer's notice row; nil in a thread's
    /// view, whose conversation's own composer shows it.
    package let trust: ConversationTrustModel?
    /// Who cannot read a message the account sent, for the message menu.
    private let unreadable: UnreadableDevicesRead
    private let query: LiveQuery<TimelineDefinition>
    /// Where history is asked for.
    private let pagination: any PaginationRequesting
    /// Where events the rows refer to but the store lacks are fetched by ID.
    private let events: any EventFetching
    /// The fetches of the reply targets the store lacks, each tried again at the best-effort backoff until it ends.
    private let replyTargets: MissingEventFetches
    /// Where echoes are read.
    private let echoSource: any EchoSource
    /// Where the live byte counts of the echoes' uploads are read: the process's transfer board.
    private let uploadSource: any UploadProgressSource
    /// Task tracking shared with the model’s upload followers.
    private let taskActivity: Activity
    /// The freshness reports.
    private let board: FreshnessBoard
    /// The warm windows of recently shown rooms.
    private let warm: WarmTimelines
    /// Commits of outgoing items, which refresh the echoes, and of trust (an identity pin changed, accepted or verified),
    /// which refresh who a held echo waits for, so its row names the people holding it now.
    private let echoChanges: ChangeSubscription
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The listener, echo and pagination tasks.
    private let tasks: ModelTasks
    /// What the window shows.
    private var storedContent = TimelineContent.loading
    /// The echo rows.
    private var storedEchoes: [TimelineItem] = []
    /// Whether the echoes were read once.
    private var echoesRead = false
    /// The messages this window's own message box submitted (`noteBoxSends`): only their echoes move the window to its
    /// newest rows.
    private var boxSends: Set<TransactionId> = []
    /// What runs once the echo of a box send is drawn (`whenEchoDrawn`), by transaction, with the echo read it waits for.
    private var drawWaiters: [TransactionId: EchoDrawWaiter] = [:]
    /// The events from devices their senders have not cross-signed that the user chose to show (`UnverifiedDeviceHold`).
    private var storedShownFromUnverifiedDevices: Set<EventId> = []
    /// The echoes as the last echo read gave them, each with the phase its row records.
    private var recordedEchoes: [OutgoingEchoItem] = []
    /// The items whose Delete the queue refused (`noteRefusedDelete(_:)`), kept while they are in the queue.
    private var refusedDeletes: Set<TransactionId> = []
    /// The mentioned people this timeline asked the loader for, each once (`resolveMentioned`).
    private var askedMentioned: Set<UserId> = []
    /// Sends that left the outgoing rows because the store placed their event, kept as sent until a window read of the
    /// version that placed them shows the event (`refreshEchoes`): the send queue's read and the window's read of one
    /// sync commit land in either order, and a message must never leave the list between them.
    private var placedEchoes: [PlacedEcho] = []
    /// The main timeline's uploads into the room's threads as the last echo read gave them: sent from the conversation
    /// card (Reply in Thread), they show in no row of this timeline but in its card's upload status.
    private var recordedThreadUploads: [OutgoingEchoItem] = []
    /// The uploads this timeline's card started (`noteCardUploads`): its composer's files and the files Send as File sent
    /// from its rows. They tell the conversation card's uploads into a thread from the thread card's, and the thread
    /// card's own uploads from those the conversation's box sent into the same thread.
    private var cardSends: Set<TransactionId> = []
    /// The uploading echoes sent from this timeline's card, each with its live figure.
    private var storedCardUploads: [TimelineItem] = []
    /// The echoes uploading now, by transaction: the live counts of each one's files and the followers that keep them.
    private var uploads: [TransactionId: UploadFollow] = [:]
    /// The backward history request.
    private var storedBackward = PaginationActivity.idle
    private var storedFreshness: StreamFreshness
    /// The number of the last echo read started.
    private var lastEchoRead: UInt64 = 0
    private var shownEchoRead: UInt64 = 0
    /// Whether this model asked DC to place the event it is focused on.
    private var focusRequest = FocusRequest.notAsked
    /// Where the focus on an event stands.
    private var storedFocus = EventFocus.none
    /// Whether the focused event's unavailable answer was already asked again when connectivity returned (once per
    /// focus).
    private var focusRetry = FocusRetry.armed
    /// Where the last jump to date stands.
    private var storedDateJump = DateJump.idle
    /// The day and direction of the last jump to a date asked, for Try Again after it failed.
    private var lastDateJump: (day: Date, direction: PaginationDirection)?
    /// The number of the last jump to date asked, so the answer of a superseded jump is ignored.
    private var dateJumps: UInt64 = 0
    /// The last jump to date that landed, which the transcript centres once.
    private var storedDateLanding: DateJumpLanding?
    /// Whether this thread view asked DC to seed and fill its thread's order.
    private var threadStart = ThreadStartRequest.notAsked
    /// Whether `retryOlder()` asked the window's failed read again and its answer is not applied yet.
    private var failedReadRetry = FailedReadRetry.notAsked
    /// The formatter, whose calendar turns a day into the instant a jump to date asks for and in which the rows' times,
    /// and the Seen by list's, are written.
    package let formatter: TimeFormatter
    /// The clock a new echo is stamped with.
    private let echoClock: any EchoClock
    /// Each echo's stamp, from the read that first found it, so it keeps its place and time until the placed event
    /// replaces it.
    private var echoReadings: [TransactionId: EchoClockReading] = [:]
    /// The observation of the Mac's clock being set, after which the echoes' stamps are told again on the new clock.
    private var clockSet: NotificationObservation?
    /// The wake of the next echo to take the pending look, on the echo clock: its instant and the task sleeping until it.
    private var pendingLookWake = PendingLookWake.none
    /// The task sleeping on the echo clock until the bound of the linked message being placed, which a new focus replaces.
    private var focusBoundWake: ModelTasks?
    /// Who the trust policy holds this room's sends back for, read while an echo is blocked by it.
    private var heldBy: [HeldPerson] = []
    /// The account's user, which a trust-policy read leaves out.
    private let ownUser: UserId
    /// The store's readers, for the trust-policy read.
    private let reader: any SnapshotReading
    /// The most stored rows a window grows to while they draw too few rows (`TimelineRows.storedCap`).
    private let storedRowCap: Int

    /// The timeline of `room` in `context`'s account, starting at `anchor`, leaving out the activity lines `visibility`
    /// hides; its window grows to `storedRowCap` stored rows while they draw too few, the context's cap unless a test
    /// gives one.
    package init(
        context: TimelineContext, room: RoomId, thread: ThreadSelection, anchor: TimelineAnchor = .liveEnd, visibility: ActivityLineVisibility = .everything,
        storedRowCap: Int? = nil, startImmediately: Bool = false, compactOpening: Bool = false, prepared: PreparedTimelineOpening? = nil,
        justCreated: Bool = false
    ) {
        self.storedRowCap = max(storedRowCap ?? context.storedRowCap, TimelineRows.maximum.value)
        tasks = ModelTasks(taskActivity: context.feed.taskActivity)
        taskActivity = context.feed.taskActivity
        account = context.account
        self.room = room
        self.thread = thread
        capabilities = context.capabilities
        roomCapabilities = RoomCapabilitiesModel(
            room: room, own: context.ownUser, reader: context.reader, feed: context.feed, scheduler: context.scheduler)
        forwarding = context.forwarding
        seenBy = MessageReadersReading(room: room, thread: thread, account: context.ownUser, readers: context.reader)
        pollDetailsReading = PollDetailsReading(room: room, account: context.ownUser, readers: context.reader)
        feed = context.feed
        reactionsList = ReactionsListReading(room: room, account: context.ownUser, readers: context.reader)
        let key = TimelineKey(account: context.account, room: room, thread: thread)
        let opening = prepared.flatMap { $0.matches(key, at: anchor, visibility: visibility) ? $0 : nil }
        if let initial = opening?.intro {
            context.warm.remember(initial, for: key)
        }
        intro =
            thread == .main
            ? TranscriptIntroModel(
                room: room, own: context.ownUser, formatter: context.formatter, reader: context.reader, feed: context.feed, start: .whenAsked,
                warm: (context.warm, key))
            : nil
        trust =
            thread == .main ? ConversationTrustModel(room: room, own: context.own, reader: context.reader, feed: context.feed, start: .whenAsked) : nil
        unreadable = UnreadableDevicesRead(room: room, own: context.own, reader: context.reader)
        echoClock = context.clock
        ownUser = context.ownUser
        reader = context.reader
        pagination = context.pagination
        events = context.events
        replyTargets = MissingEventFetches(events: context.events, clock: context.retryClock, taskActivity: context.feed.taskActivity)
        echoSource = context.echoes
        uploadSource = context.uploads
        board = context.freshness
        warm = context.warm
        storedFreshness = context.freshness.freshness(of: context.account)
        formatter = context.formatter
        if case .main = thread, case .around(let event) = anchor {
            storedFocus = .placing(event)
        }
        echoChanges = context.feed.subscribe([.outgoing, .trust])
        let warmWindow = opening?.window ?? Self.warmStart(of: key, at: anchor, visibility: visibility, in: context.warm)
        if let warmWindow {
            storedContent = .loaded(warmWindow)
        }
        let parameters = opening?.parameters ?? Self.openingParameters(
            room: room, thread: thread, anchor: anchor,
            rows: Self.firstRows(of: warmWindow, cap: self.storedRowCap, opening: compactOpening), formatter: context.formatter,
            visibility: visibility)
        query = LiveQuery(
            definition: TimelineDefinition(own: context.own, documents: context.warm.documents, createdRoom: justCreated ? room : nil),
            parameters: parameters,
            reader: context.reader, feed: context.feed, scheduler: context.scheduler)
        // This exact opening is already on screen. Validate its store version once after
        // subscribing. A different version takes the ordinary read and prepares changed text.
        let verifying = opening.map { page in
            var confirmed = page.window.value
            confirmed.prewarm = []
            return Versioned(value: confirmed, version: page.window.version)
        }
        query.previousOutput = { [weak self] in self?.storedContent.displayed?.value }
        query.start(readImmediately: startImmediately, readOnWake: true, verifying: verifying) { [weak self] application in
            self?.applied(application)
        }
        if let pending = opening?.pending {
            recordedEchoes = pending.records
            stampEchoes(from: pending.items)
            showEchoes()
        }
        let echoWakeups = echoChanges.wakeups
        tasks.spawn { [weak self] in
            await self?.refreshEchoes()
            for await _ in echoWakeups {
                await self?.refreshEchoes()
            }
        }
        let freshnessChanges = context.freshness.changes(of: context.account)
        tasks.spawn { [weak self] in
            for await _ in freshnessChanges {
                self?.refreshFreshness()
            }
        }
        clockSet = NotificationObservation(center: .default, names: [.NSSystemClockDidChange], object: nil, delivery: .mainQueue) { [weak self] in
            self?.showEchoes()
        }
        if let opening {
            placeFocusedEvent(in: opening.window.value)
        }
    }

    private static func openingParameters(
        room: RoomId, thread: ThreadSelection, anchor: TimelineAnchor, rows: TimelineRows, formatter: TimeFormatter, visibility: ActivityLineVisibility
    ) -> TimelineParameters {
        var parameters = TimelineParameters(room: room, thread: thread, anchor: anchor, rows: rows, formatter: formatter, visibility: visibility)
        if case .main = thread {
            parameters.unread = UnreadHoldBox()
            if anchor == .readPosition {
                parameters.opening = TimelineOpening(openedAt: SystemEchoClock().now())
            }
        }
        return parameters
    }

    /// Computes the first local page without starting a live model, history fetch, or read receipt.
    package static func prepareOpening(
        context: TimelineContext, key: TimelineKey, at anchor: TimelineAnchor, visibility: ActivityLineVisibility, speculative: Bool,
        includingPending: Bool = false
    ) async -> PreparedTimelineOpening? {
        let definition = TimelineDefinition(own: context.own, documents: context.warm.documents)
        // A centred window spends half its rows above the saved top row. A compact live-end
        // page would leave too little below it to restore the offset on the first frame.
        let rows: TimelineRows = if case .around = anchor { .page } else { .opening }
        let parameters = openingParameters(
            room: key.room, thread: key.thread, anchor: anchor, rows: rows, formatter: context.formatter, visibility: visibility)
        // An outgoing row marks its own room. Account-wide intent progress can
        // affect pending sends, but it cannot change another room's stored messages.
        let dirty = speculative || includingPending ? context.feed.latch {
            definition.touches($0.changes, parameters: parameters)
                || $0.changes.touches([.outgoing], in: key.room)
                || (includingPending && $0.changes.scopes(of: .outgoing).contains(.account))
                || (key.thread == .main && ChangeMatch.touches($0.changes, kinds: [.roomState], room: key.room))
        } : nil
        async let outgoing = includingPending ? try? context.echoes.echoes(in: key.room) : nil
        guard let (window, intro) = await readOpening(definition, parameters: parameters, reader: context.reader),
            dirty?.isSet != true, !Task.isCancelled, !window.value.items.isEmpty
        else { return nil }
        if let placement = window.value.openingPlacement {
            parameters.opening?.apply(placement)
        }
        var opening = PreparedTimelineOpening(key: key, parameters: parameters, window: window, intro: intro, dirty: dirty)
        // A warm window contains only placed events. Include durable in-flight sends on
        // the first draw, while the usual live read picks up submissions and delivery.
        if let items = await outgoing {
            let local = items.filter {
                $0.submittedAt != nil && isOnItsWay($0.phase) && matches($0.thread, in: key.thread)
            }
            if !local.isEmpty { opening.pending = (local, await records(for: local, refused: [], editsFrom: items)) }
        }
        return opening.isCurrent && !Task.isCancelled ? opening : nil
    }

    @concurrent private nonisolated static func readOpening(
        _ definition: TimelineDefinition, parameters: TimelineParameters, reader: any SnapshotReading
    ) async -> (LoadedTimeline, TranscriptIntro?)? {
        guard let page = try? await reader.read({ snapshot throws(StoreFailure) -> (TimelinePage, TranscriptIntro?)? in
            guard !Task.isCancelled else { return nil }
            let page = try definition.read(parameters, in: snapshot)
            // A real history gap still needs pagination. For a short room whose start is already present,
            // get the introduction in this same local read. A missing summary must never hold up messages.
            guard parameters.thread == .main, case .boundary(.roomStart) = page.rows.first?.content else { return (page, nil) }
            let facts = IntroRead(room: parameters.room, own: definition.account, formatter: parameters.formatter, reader: reader)
            guard case .known(let intro) = try? facts.read(in: snapshot) else { return (page, nil) }
            return (page, intro)
        }), let (value, intro) = page.value, !Task.isCancelled else { return nil }
        let output = definition.build(value, parameters: parameters, prior: nil)
        return (LoadedTimeline(value: output, version: page.version), intro)
    }

    /// The window a timeline opened at `anchor` shows while its first read runs: its warm window (the conversation's last
    /// window at its live end) when it opens at the live end, or when it opens around a message that window draws as a
    /// row (a search result, a link or a notification to a recent message), whose rows the list then draws without
    /// waiting for the read, centred on the message, rather than an empty list under the conversation's header until the
    /// read around it answers (a search result's conversation opened beside the results with no rows for 110 ms,
    /// 2026-12-05). Only use a window that contains the message and matches today's visibility choices.
    private static func warmStart(
        of key: TimelineKey, at anchor: TimelineAnchor, visibility: ActivityLineVisibility, in warm: WarmTimelines
    ) -> LoadedTimeline? {
        switch anchor {
        case .liveEnd:
            return warm.window(for: key, visibility: visibility)
        case .around(let event):
            guard case .main = key.thread, let window = warm.window(for: key, visibility: visibility),
                  window.value.items.contains(where: { $0.shownEvent == event }) else {
                return nil
            }
            return window
        case .before, .after, .readPosition, .threadBefore, .threadAfter:
            return nil
        }
    }

    /// The stored rows the first read of a window asks for: a page, or as many as the warm window of the timeline holds
    /// (within the cap), so a conversation opened again reads the window it shows rather than a page of it. Read as a
    /// page, the warm window of a conversation whose newest stretch folds to one line was replaced by that line alone
    /// and grew back, the messages before it gone for two updates each time it was opened (2026-11-17).
    private static func firstRows(of warm: LoadedTimeline?, cap: Int, opening: Bool) -> TimelineRows {
        if let warm {
            return TimelineRows(reading: min(max(warm.value.cursors.count, TimelineRows.page.value), cap))
        }
        // Start an interactive open with enough rows for the first screen. The viewport asks for full pages as needed.
        return opening ? .opening : .page
    }

    /// What the window shows.
    package var content: TimelineContent {
        registrar.access(self, keyPath: \.content)
        return storedContent
    }

    /// The events from devices their senders have not cross-signed that the user chose to show in this timeline, with
    /// Show Message (`UnverifiedDeviceHold`); every other such event stays collapsed. Never stored: a timeline opened
    /// again collapses them again.
    package var shownFromUnverifiedDevices: Set<EventId> {
        registrar.access(self, keyPath: \.shownFromUnverifiedDevices)
        return storedShownFromUnverifiedDevices
    }

    /// Shows `event`, a message from a device its sender has not cross-signed, in this timeline (Show Message).
    package func showFromUnverifiedDevice(_ event: EventId) {
        guard !storedShownFromUnverifiedDevices.contains(event) else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.shownFromUnverifiedDevices) {
            _ = storedShownFromUnverifiedDevices.insert(event)
        }
    }

    /// The echo rows, shown after the window while it reaches the live end.
    package var echoes: [TimelineItem] {
        registrar.access(self, keyPath: \.echoes)
        return storedEchoes
    }

    /// The echoes uploading now that were sent from this timeline's card, each with its live figure, for the composer's
    /// upload status (DESIGN.md 3.11.8). For the main timeline: every upload of the main timeline, and those its card sent
    /// into the room's threads (`noteCardUploads`), whose rows show in no timeline of this card. For a thread: only the
    /// uploads its own card sent (`noteCardUploads`), never one the conversation's box sent into the thread.
    package var cardUploads: [TimelineItem] {
        registrar.access(self, keyPath: \.cardUploads)
        return storedCardUploads
    }

    /// This timeline's card is about to send files under `transactions` (its composer's files, or Send as File on one of
    /// its rows): they count as this card's uploads. Noted before the send is recorded, so the first echo read already
    /// knows them.
    package func noteCardUploads(_ transactions: some Sequence<TransactionId>) {
        cardSends.formUnion(transactions)
    }

    /// The sends noted under `transactions` will never be recorded (the file could not be staged, or its command could
    /// not be recorded): their notes go, since no echo read will ever find them.
    package func forgetCardUploads(_ transactions: some Sequence<TransactionId>) {
        cardSends.subtract(transactions)
    }

    /// How many sends of this card are noted and not yet seen done: a test's view of the notes.
    package var notedCardUploads: Int {
        cardSends.count
    }

    /// The rows the table shows: the window, then the echoes when the window holds the newest rows (a main window that
    /// reaches the live end, or a thread's, which is always the thread's newest replies, `ThreadRowsQuery.latest`), each
    /// placed in its sender's run (`TranscriptRuns`, DESIGN C40), so a reply on its way or failed shows in its thread as a
    /// message does in the conversation. An echo of a day the window does not end on gets that day's divider before it,
    /// as its placed event will. While a read fails and the last window stays shown, its echoes stay after it, so a
    /// failed message keeps its row and its fixes.
    package var rows: [TimelineItem] {
        if let start = invitationStart {
            return start
        }
        switch content {
        case .loaded(let loaded), .failedKeeping(let loaded, _):
            let output = loaded.value
            guard holdsNewest(output) else {
                let edges = windowEdges
                let items =
                    (edges.older ? [TimelineItem(id: .windowEdge(.older), content: .windowEdge(.older))] : []) + output.items
                    + (edges.newer ? [TimelineItem(id: .windowEdge(.newer), content: .windowEdge(.newer))] : [])
                return TranscriptRuns.placed(items, own: output.own)
            }
            let received = output.items + output.storedThreadReplies
            if windowEdges.older {
                let placed = Set(received.map(\.id))
                let shown = echoes.filter { !Self.isPlaced($0, among: placed) }
                let items = [TimelineItem(id: .windowEdge(.older), content: .windowEdge(.older))] + received
                return TranscriptRuns.placed(items + Self.dated(shown, after: received, formatter: formatter), own: output.own)
            }
            let placed = Set(received.map(\.id))
            let shown = echoes.filter { !Self.isPlaced($0, among: placed) }
            let paired = Self.sendsShownAsTheirEvents(shown, in: received)
            let items = paired.isEmpty ? received : received.filter { !paired.contains($0.id) }
            return TranscriptRuns.placed(items + Self.dated(shown, after: items, formatter: formatter), own: output.own)
        case .loading, .failed:
            return TranscriptRuns.placed(content.items)
        }
    }

    /// An invitation the account has not answered whose window holds no start of its own: the intro opens it, saying who
    /// invited the account (DESIGN 3.15.2), with whatever the store holds of the conversation after it and no window
    /// edge or gap, since nothing older or newer can be read before joining (A80). Nil for every other conversation, and
    /// once the window reaches the room's real start.
    private var invitationStart: [TimelineItem]? {
        guard case .known(let facts)? = intro?.state, facts.invitation != nil else {
            return nil
        }
        let stored: [TimelineItem]
        let own: OwnSender?
        switch content {
        case .loaded(let loaded), .failedKeeping(let loaded, _):
            stored = loaded.value.items
            own = loaded.value.own
        case .loading, .failed:
            stored = []
            own = nil
        }
        guard !stored.contains(where: { $0.content == .boundary(.roomStart) }) else {
            return nil
        }
        let held = stored.filter { item in
            switch item.content {
            case .gap, .boundary, .windowEdge: false
            default: true
            }
        }
        return TranscriptRuns.placed([TimelineItem(id: .invitationStart, content: .boundary(.roomStart))] + held, own: own)
    }

    /// Only attached for a sidebar selection that submitted a read. A failed write
    /// restores both the sidebar badge and the action above the conversation.
    package weak var openingList: RoomListModel?

    /// The active batch of unread messages above the transcript.
    package var unreadSince: UnreadSince? {
        guard case .main = thread, case .event(_, let since) = shownOutput?.unreadStart, openingList?.isOpeningRead(room) != true else {
            return nil
        }
        return since
    }

    /// Whether the store counted anything of the main timeline unread at the window's last read, whatever the window
    /// shows of it: what Escape marks read (R10).
    package var anythingUnread: Bool {
        guard case .main = thread else {
            return false
        }
        return shownOutput?.anythingUnread ?? false
    }

    /// The arrival divider stays at the original reading position after the action above it has gone.
    package var showsUnreadStart: Bool {
        guard case .main = thread else { return false }
        return shownOutput?.items.contains { $0.content == .readMarker } ?? false
    }

    /// Distinguishes a confirmed removal from a row outside the loaded window.
    package func hidesRemovedMessage(_ event: EventId) -> Bool {
        shownOutput?.hiddenRemovals.contains(event) == true
    }

    /// The output the window shows, if any.
    private var shownOutput: TimelineOutput? {
        switch content {
        case .loaded(let loaded), .failedKeeping(let loaded, _): loaded.value
        case .loading, .failed: nil
        }
    }

    /// Mark as Read was pressed (the bar's button, Escape): the New line and the bar go at once, without waiting for the
    /// receipt to clear the count, and the next unread messages after it start a line of their own.
    package func markedRead() {
        guard case .main = thread, let box = query.parameters.unread else {
            return
        }
        box.dismiss()
        query.update(query.parameters.dismissing())
    }

    /// Mark Unread from Here was chosen: the New line and the bar take the store's next answer, above the chosen message,
    /// instead of keeping the line the window held.
    package func markedUnread() {
        guard case .main = thread, let box = query.parameters.unread else {
            return
        }
        box.release()
    }

    /// Whether the person may be reading this timeline now (`reading`: its window key and visible with the session
    /// active, and no other tab over it). While not, the New line and the bar follow what the store counts unread at
    /// every read; once the person may read it again, one read starts at the next frame and its answer is the line they
    /// read from, which the hold keeps (R10, the lead's decision 2026-11-22). A thread's timeline holds no line.
    package func windowReading(_ reading: Bool) {
        guard case .main = thread, let box = query.parameters.unread else {
            return
        }
        if !reading {
            box.away()
        } else if box.returned() {
            query.refresh()
        }
    }

    /// Whether the window holds the timeline's newest rows: the live end of the main timeline, a thread's newest reply.
    package var holdsNewestRows: Bool {
        switch content {
        case .loaded(let loaded), .failedKeeping(let loaded, _): holdsNewest(loaded.value)
        case .loading, .failed: false
        }
    }

    /// Whether `output` holds the newest rows, where echoes follow: a main window that reaches the live end, or a thread's
    /// page of its newest replies (`ThreadRowsQuery.latest`), which never reads as at the live end; not a thread page the
    /// card moved back from them (`TimelineAnchor.threadBefore`).
    private func holdsNewest(_ output: TimelineOutput) -> Bool {
        switch thread {
        case .thread: output.holdsThreadNewest
        case .main: Self.reachesLiveEnd(output.liveEdge)
        }
    }

    /// Who has read `event` of this timeline up to or past it, newest receipt first, read from the store now: what the
    /// Seen by row of a message's More actions menu lists when the menu opens (owner 2026-11-08). In a thread's view a
    /// reply counts the thread's receipts and unthreaded ones, and the thread's root, a main-timeline event, counts the
    /// main timeline's; `.unknown` when the store does not place the event in the room's live sequence.
    package func readers(of event: EventId) async -> SeenBy {
        await seenBy.readers(of: event)
    }

    /// Who has read `event` of this timeline, without `sender`, newest receipt first and unnamed, read from the store now:
    /// the order the Seen by sheet pages through. Nil when the store cannot say. Reading sends nothing.
    package func readerOrder(of event: EventId, excluding sender: UserId?) async -> [MessageReader]? {
        await seenBy.order(of: event, excluding: sender)
    }

    /// The room's read positions moving from now on, which the Seen by sheet follows while it is open.
    package func receiptChanges() -> RoomReceiptChanges {
        RoomReceiptChanges(room: room, feed: feed)
    }

    /// `readers` with their names and pictures in the room; nil when the store cannot be read.
    package func named(_ readers: [MessageReader]) async -> [NamedReader]? {
        await seenBy.named(readers)
    }

    /// Who voted for which answer of the poll `event` and who has not, read from the store now: what Poll Details lists
    /// when it opens (DESIGN C44); `.unknown` when the store holds no results for it.
    package func pollDetails(of event: EventId) async -> PollDetails {
        await pollDetailsReading.details(of: event)
    }

    /// Everyone who reacted to `event`, each key's people the earliest first, read from the store now: what the reactions
    /// list shows when it opens (owner report R3); `.unknown` when the store does not hold the event.
    package func reactions(of event: EventId) async -> ReactionsList {
        await reactionsList.reactions(of: event)
    }

    /// The account joined before its first sync of the room supplied a timeline.
    package var awaitsFirstHistory: Bool {
        guard let output = shownOutput else { return false }
        return output.liveEdge == .sealed && output.cursors.isEmpty
    }

    /// Whether the window shown reaches the live end, so rows that appear after its last row arrived (the jump pill
    /// counts them) rather than came with a page of history loaded forward.
    package var reachesLiveEnd: Bool {
        switch content {
        case .loaded(let loaded), .failedKeeping(let loaded, _): Self.reachesLiveEnd(loaded.value.liveEdge)
        case .loading, .failed: false
        }
    }

    /// Whether a window whose live end stands at `edge` ends at the live end.
    private static func reachesLiveEnd(_ edge: LiveEdgeState) -> Bool {
        switch edge {
        case .continuous, .gapAtEnd, .sealed: true
        case .notAtLiveEnd: false
        }
    }

    /// `echoes` after `rows`, each first echo of a day other than the window's last divider's preceded by that day's
    /// divider (DESIGN C45: every day has a divider), anchored on the echo. The builder puts a divider above the first
    /// dated row of each day, collapsed runs of membership changes included, so the last divider is the day the window
    /// ends on.
    static func dated(_ echoes: [TimelineItem], after rows: [TimelineItem], formatter: TimeFormatter) -> [TimelineItem] {
        var lastDay = rows.last { if case .daySeparator = $0.content { true } else { false } }.flatMap { row -> DayStamp? in
            if case .daySeparator(let separator) = row.content { separator.day } else { nil }
        }
        var result: [TimelineItem] = []
        result.reserveCapacity(echoes.count + 1)
        for echo in echoes {
            if case .outgoing(let item) = echo.content, let stamp = item.stamp, let day = try? formatter.dayStamp(of: stamp.instant), day != lastDay {
                lastDay = day
                result.append(
                    TimelineItem(
                        id: .daySeparator(day, before: .outgoing(item.transaction)),
                        content: .daySeparator(DaySeparatorItem(day: day, text: formatter.day(of: stamp.instant)))))
            }
            result.append(echo)
        }
        return result
    }

    /// Whether this cold opening has already placed its first unread row.
    private var placedOpeningUnread = false

    /// Whether the cold opening has an unread page that the viewport has yet to place.
    package var needsOpeningUnreadPlacement: Bool {
        !placedOpeningUnread && query.parameters.opening?.applied == .unread
    }

    /// The viewport placed the opening's New line with the unread rows.
    package func placedUnreadOpening() {
        placedOpeningUnread = true
    }

    /// The opening's choice of its first unread message arrives as not yet placed, carried by a later read of the same
    /// window after its rows already showed (row B46): tests stage that order, which the store's timing gives only under
    /// load.
    package func receiveLateUnreadChoice() {
        placedOpeningUnread = false
        var parameters = query.parameters
        let opening = TimelineOpening(openedAt: SystemEchoClock().now())
        opening.apply(.unread)
        parameters.opening = opening
        query.update(parameters)
    }

    /// The opening as the model holds it, for a staged test's failure message: its choice, whether it was placed, the
    /// anchor.
    package var openingStateForTests: String {
        "choice \(String(describing: query.parameters.opening?.applied)), placed \(placedOpeningUnread), anchor \(query.parameters.anchor)"
    }

    /// Typing or scrolling owns the reading position from now on, even if an unread read is in flight.
    package func keepOpeningPosition() {
        let parameters = query.parameters
        guard let opening = parameters.opening, opening.applied != .liveEnd, !placedOpeningUnread else {
            return
        }
        query.update(parameters.moved(to: .liveEnd, rows: parameters.rows))
    }

    /// The timeline's first rows are on screen: the intro and the trust statement start reading now, so a cold room's
    /// first rows wait for no read but the window's (ES-B3). Later calls do nothing.
    package func rowsShown() {
        intro?.start()
        trust?.start()
    }

    /// Who cannot read `event`, a message the account sent, read from the store now: the people whose devices this Mac
    /// withheld its key from, which the message's More actions menu lists under its delivery row.
    package func unreadable(of event: EventId) async -> [UnreadablePerson] {
        await unreadable.people(of: event)
    }

    /// The thread's root as the thread window's last read shows it (DESIGN.md C54: the card's first row, live with its
    /// reactions, reply count, edits and removal): `.read(nil)` when the store does not hold it, `.notRead` before the
    /// first read and after a first failure, and `.read(nil)` in the main timeline once read.
    package var threadRoot: ThreadRootRead {
        switch content {
        case .loaded(let loaded), .failedKeeping(let loaded, _):
            let output = loaded.value
            guard let root = output.threadRoot, holdsNewest(output), !echoes.isEmpty else {
                return .read(output.threadRoot)
            }
            var counted = output.items + output.storedThreadReplies
            if let send = output.countedSend { counted.append(send) }
            return .read(Self.includingSends(in: root, echoes: echoes, received: counted))
        case .loading, .failed: return .notRead
        }
    }

    /// The divider belongs in the same frame as the first reply. Count only local rows that add a reply,
    /// following the same transaction links and unlinked server echoes as the visible rows. A failed send
    /// is still available to retry but contributes nothing until it is on its way again.
    static func includingSends(in root: TimelineItem, echoes: [TimelineItem], received: [TimelineItem]) -> TimelineItem {
        let placed = Set(received.map(\.id))
        let sending = echoes.filter { row in
            guard case .outgoing(let item) = row.content, !isPlaced(row, among: placed) else { return false }
            if case .sent = item.phase { return true }
            return isOnItsWay(item.phase)
        }
        guard !sending.isEmpty else { return root }
        let added = Int64(sending.count - sendsShownAsTheirEvents(sending, in: received).count)
        guard added > 0 else { return root }
        return root.withHeader { header in
            func including(_ count: Int64) -> Int64 { min(count, Int64.max - added) + added }
            switch header.thread {
            case .none:
                header.thread = .root(replies: .exact(added), participation: .yes)
            case .root(.exact(let count), let participation):
                header.thread = .root(replies: .exact(including(count)), participation: participation)
            case .root(.approximate(let count), let participation):
                header.thread = .root(replies: .approximate(atLeast: including(count)), participation: participation)
            }
        }
    }

    /// The window's rows of own events that are the echoes `shown` and not yet linked to their transactions: a server
    /// that leaves `transaction_id` off the event it syncs back (the spec says it must not) lets the store link the event
    /// to its send only when the send's answer arrives, so for a moment the window holds the event under its event ID
    /// while the echo is still on its way (owner's server unknown, 2026-11-17). The echo's row stands for both: the
    /// event's row is left out while the echo is the event's own (`.sent` to it), or while the echo is the conversation's
    /// only send on its way whose words the event carries exactly. The echo's own life on the wire bounds it: a send that
    /// fails or is given up stops being on its way, and the event shows. Once linked, the window names the event by the
    /// transaction and the echo leaves (`isPlaced`): one row, one name, throughout.
    static func sendsShownAsTheirEvents(_ shown: [TimelineItem], in items: [TimelineItem]) -> Set<TimelineRowID> {
        var paired: Set<TimelineRowID> = []
        var onItsWay: [RichDocument: [TransactionId]] = [:]
        for echo in shown {
            guard case .outgoing(let item) = echo.content else {
                continue
            }
            if case .sent(let event) = item.phase {
                paired.insert(.item(.event(event)))
            } else if isOnItsWay(item.phase), item.media == nil, let body = item.body {
                let document = item.document ?? RichContent.document(plainBody: body.revealForDisplay())
                onItsWay[document, default: []].append(item.transaction)
            }
        }
        guard !onItsWay.isEmpty else {
            return paired.intersection(items.map(\.id))
        }
        var unlinked: [RichDocument: [TimelineRowID]] = [:]
        for row in items {
            guard case .item(.event) = row.id, case .message(let message) = row.content, message.header.authorship == .own else {
                continue
            }
            unlinked[message.document, default: []].append(row.id)
        }
        for (document, sends) in onItsWay where sends.count == 1 {
            if let rows = unlinked[document], rows.count == 1 {
                paired.insert(rows[0])
            }
        }
        return paired.intersection(items.map(\.id))
    }

    /// Whether an echo's message is already a row of the window: one row per transaction, whichever of the two reads
    /// (the window's, the send queue's) saw the event first. The window names an event this device sent by its
    /// transaction once the store links them (`SentTransactions`), so the echo of that transaction is that row; an echo
    /// the server answered whose event the window holds under its event ID (stored before the link) is that row too.
    /// Without this, a sync that brought the event in before the queue's next read showed the message twice, and every
    /// row above it moved up by a row and back down (owner 2026-11-17).
    private static func isPlaced(_ echo: TimelineItem, among placed: Set<TimelineRowID>) -> Bool {
        guard case .outgoing(let item) = echo.content else {
            return false
        }
        // A row named by its event is not yet linked to this send: the echo stands for it (`sendsShownAsTheirEvents`).
        return placed.contains(.item(.outgoing(item.transaction)))
    }

    /// The backward history request.
    package var backward: PaginationActivity {
        registrar.access(self, keyPath: \.backward)
        return storedBackward
    }

    /// Where the focus on an event stands (DC 7.5): `none` unless the window was focused on an event.
    package var focus: EventFocus {
        registrar.access(self, keyPath: \.focus)
        return storedFocus
    }

    /// Where the last jump to date stands (DC 9.9).
    package var dateJump: DateJump {
        registrar.access(self, keyPath: \.dateJump)
        return storedDateJump
    }

    /// The last jump to date that landed and the message it landed on, numbered so a second jump to the same message
    /// centres it again.
    package var dateLanding: DateJumpLanding? {
        registrar.access(self, keyPath: \.dateJump)
        return storedDateLanding
    }

    /// The account's stream freshness, rendered with the timeline (STARTUP-06).
    package var freshness: StreamFreshness {
        registrar.access(self, keyPath: \.freshness)
        return storedFreshness
    }

    /// Whether Forward… has a conversation to send to (DESIGN.md 3.8.5), which decides whether the rows offer it: the
    /// account's answer, observed through its model; unknown where the context follows none.
    package var forwardReach: ForwardReach {
        forwarding?.current ?? .unknown
    }

    /// The cache key of this timeline.
    package var key: TimelineKey {
        TimelineKey(account: account, room: room, thread: thread)
    }

    /// Where the window sits.
    package var anchor: TimelineAnchor {
        query.parameters.opening?.applied?.anchor ?? query.parameters.anchor
    }

    /// Back from a reply can reuse the page still visible in the thread panel.
    /// The same freshness check as a warm conversation excludes a changed or
    /// superseded page. In-flight messages need the ordinary opening read.
    package func threadPreview(at event: EventId) -> PreparedTimelineOpening? {
        guard case .thread = thread, anchor == .around(event), echoes.isEmpty,
              case .loaded(let page) = storedContent, let changed = query.watchCurrentOutput() else { return nil }
        return PreparedTimelineOpening(key: key, parameters: query.parameters, window: page, intro: nil, dirty: changed)
    }

    /// How many reads of the window the model has taken, failed ones too: a list that draws the same rows from a new
    /// window (a window that grew through rows that draw nothing) asks again for what lies beyond it.
    package private(set) var windowReads: UInt64 = 0
    /// The window read at which `loadOlder()` last moved the window. Until that move is read, `loadNewer()` asks for
    /// nothing: a list short enough to ask both ways in one pass grows its window toward older rows first, above the
    /// rows it shows at its foot, rather than having that read replaced by a newer one that pushes them up.
    private var olderMovedAt: UInt64?

    package var windowRows: TimelineRows {
        query.parameters.rows
    }

    /// The query's counts (tests and diagnostics).
    package var statistics: LiveQueryStatistics {
        query.statistics
    }

    /// Allows the view to warm its text caches between a successful read and its display frame.
    package func prepareForDisplay(_ prepare: @escaping @MainActor (TimelineOutput) async -> Void) {
        query.prepareForDisplay = prepare
    }

    /// How many reads of the send queue the model has shown (tests and diagnostics): a test waits for a read made after a
    /// change it made to the queue, whatever that read changes on screen.
    package var echoReadsShown: UInt64 {
        shownEchoRead
    }

    /// The tasks the model owns, the followers of its uploading echoes included (tests check none outlives it).
    package var runningTasks: Int {
        uploads.values.reduce(tasks.count + query.runningTasks + replyTargets.runningTasks) { $0 + $1.followers.count }
    }

    /// How many fetches of missing reply targets were asked of the loader, retries included (tests).
    package var replyTargetFetchesAsked: Int {
        replyTargets.asked
    }

    /// How many missing reply targets wait out a retry's backoff (tests).
    package var replyTargetsWaiting: Int {
        replyTargets.waitingCount
    }

    /// Returns once no fetch of a reply target is asking the loader (tests).
    package func untilReplyTargetsAsked() async {
        await replyTargets.untilIdle()
    }

    /// The tasks the model's rows query owns: its listener and any running read.
    package var queryTasks: Int {
        query.runningTasks
    }

    /// Returns once the rows query owns at most `limit` tasks (its reads handed back), or when the calling task is
    /// cancelled (tests).
    @discardableResult
    package func untilQueryRunning(atMost limit: Int) async -> TasksWaitEnd {
        await query.untilRunning(atMost: limit)
    }

    /// The view's top came near the window's top: fill a gap, grow the window, or move it toward older rows.
    ///
    /// The window's size is counted in the rows the list draws, not in the stored rows behind them (a run of joins and
    /// leaves folds into one line; hidden events draw nothing): a window that draws more than `TimelineRows.kept` rows
    /// moves, keeping its oldest `kept` drawn rows and reading a page of stored rows before them; one that draws fewer
    /// grows, dropping nothing, by a page and by as many stored rows again as drew nothing. So a move never drops a row
    /// near the viewport, the list is never handed a window that sits at its other end (which asked the window straight
    /// back: the owner's list that swapped between two sets of rows, 2026-11-16), and a stretch that draws few rows or
    /// none is read through until the window draws enough rows or the store holds no older row.
    package func loadOlder() {
        guard case .loaded(let loaded) = storedContent else {
            return
        }
        let parameters = query.parameters
        switch loaded.value.older {
        case .gap(let gap):
            requestHistory(gap)
        case .stored:
            guard case .main = thread else {
                loadOlderThread(loaded.value, parameters: parameters)
                return
            }
            if let next = olderWindow(of: loaded.value, parameters: parameters) {
                olderMovedAt = windowReads
                query.update(next)
            }
        case .boundary, .nothingStored:
            return
        }
    }

    /// `loadOlder()` in a thread, sized by the rows it draws as the main timeline's window is: a window that draws more
    /// than `TimelineRows.kept` rows moves back, keeping its oldest `kept` drawn rows; the window of the thread's newest
    /// rows that draws fewer grows (a page and as many rows again as drew nothing, up to the cap), so a newest stretch of
    /// thread events that draw nothing is read through rather than handed back and forth between the newest window and
    /// one moved back from it (2026-11-17). A window moved back holds at least `kept` drawn rows, so it moves again.
    private func loadOlderThread(_ output: TimelineOutput, parameters: TimelineParameters) {
        let cursors = output.cursors
        let starts = Self.drawnRowStarts(of: output)
        if starts.count > TimelineRows.kept {
            let end = starts[TimelineRows.kept]
            guard let anchor = Self.olderAnchor(in: cursors, at: end) else {
                return
            }
            query.update(parameters.moved(to: anchor, rows: TimelineRows(reading: min(end + TimelineRows.page.value, storedRowCap))))
            return
        }
        guard output.holdsThreadNewest else {
            guard let anchor = Self.olderAnchor(in: cursors, at: TimelineRows.kept) else {
                return
            }
            query.update(parameters.moved(to: anchor, rows: .maximum))
            return
        }
        let rows = min(cursors.count + TimelineRows.page.value + (cursors.count - starts.count), storedRowCap)
        guard rows > cursors.count else {
            return
        }
        query.update(parameters.moved(to: .liveEnd, rows: TimelineRows(reading: rows)))
    }

    /// Where each row the list draws from `output` begins among its stored rows (every stored row when the output says
    /// nothing).
    private static func drawnRowStarts(of output: TimelineOutput) -> [Int] {
        output.drawnRowStarts ?? Array(output.cursors.indices)
    }

    /// Asks again for the older rows a failed request left out, when the user asks for them (Show Original): the
    /// window's own read of the store that failed, the history fill at the window's top whose last request failed, or a
    /// thread's first open that failed. Nothing else is asked; the answer, a commit or another failure, reads the window
    /// again, and until a failed read's answer is applied `olderRows` says the rows are coming.
    package func retryOlder() {
        let loaded: LoadedTimeline
        switch storedContent {
        case .loading:
            return
        case .failed, .failedKeeping:
            failedReadRetry = .asked
            refresh()
            return
        case .loaded(let window):
            loaded = window
        }
        switch loaded.value.older {
        case .gap(let gap):
            if Self.stalled(storedBackward, at: gap) {
                setBackward(.idle)
            }
            requestHistory(gap)
        case .nothingStored where threadStart == .failed:
            refresh()
        case .nothingStored, .stored, .boundary:
            return
        }
    }

    /// Whether `loadOlder()` can still bring older rows into the window: while the first read runs or a failed read is
    /// asked again, or the window has a gap to fill, room to grow, or a main-timeline row to move back from. False once
    /// it holds the timeline's first row, after a failed read, and for a thread window that already holds as many rows
    /// as a window holds (a thread reads its newest rows only), so whatever waits for an older row knows it will not
    /// come. A thread the store holds no order for shows nothing stored until its first open (DC 8.5) is answered and
    /// read, so it stays true until then.
    package var canLoadOlder: Bool {
        olderRows == .coming
    }

    /// A room with stored history may be empty on screen because its activity lines are hidden.
    package var showsOnlyHiddenActivity: Bool {
        guard case .main = thread, case .loaded(let loaded) = storedContent, !query.parameters.visibility.hidden.isEmpty else {
            return false
        }
        let output = loaded.value
        return output.items.isEmpty && !output.cursors.isEmpty && output.older == .nothingStored && holdsNewest(output)
    }

    /// Whether the history request `activity` stopped at `gap`: its last request failed, or the server cannot fill it.
    private static func stalled(_ activity: PaginationActivity, at gap: HistoryGap) -> Bool {
        switch activity {
        case .failing(let failing, _), .unavailable(let failing): failing == gap
        case .idle, .loading: false
        }
    }

    /// Whether `loadOlder()` can still bring older rows into the window (`canLoadOlder`), or why not: the window holds
    /// the timeline's first row (or a thread window as many rows as a window holds and nothing to move back from), or
    /// the request that would bring them failed: a failed read, a history fill at the window's top whose last request
    /// failed, a thread's first open that failed (DESIGN 3.8.6 keeps a message not found apart from one that could not be
    /// loaded). A failed request is asked again by `retryOlder()`; a failed read it asked again is coming until its
    /// answer is applied.
    package var olderRows: OlderRows {
        let loaded: LoadedTimeline
        switch storedContent {
        case .loading: return .coming
        case .failed, .failedKeeping: return failedReadRetry == .asked ? .coming : .failed
        case .loaded(let window): loaded = window
        }
        switch loaded.value.older {
        case .gap(let gap):
            return Self.stalled(storedBackward, at: gap) ? .failed : .coming
        case .stored where query.parameters.rows != .maximum && (anchor == .liveEnd || (thread != .main && loaded.value.holdsThreadNewest)):
            return .coming
        case .stored:
            return Self.olderAnchor(in: loaded.value.cursors, at: TimelineRows.kept) != nil ? .coming : .none
        case .nothingStored:
            if threadStart == .failed {
                return .failed
            }
            return threadStartPending(loaded.value) ? .coming : .none
        case .boundary:
            return .none
        }
    }

    /// The view's bottom came near the window's bottom while the window does not reach the live end: move the window
    /// toward newer rows, when it holds as many rows as it may, so stored rows lie after it. A window with room left ends
    /// where the store's rows end (a gap the view fills, or an island's edge): moving it would leave the rows the reader
    /// reads, a linked message among them, for a window after its last row, which holds nothing.
    ///
    /// As `loadOlder()` does toward older rows, the size is counted in drawn rows: a window that draws more than
    /// `TimelineRows.kept` rows moves, keeping its newest `kept` drawn rows and reading a page of stored rows after them;
    /// one that draws fewer grows from its own first row, dropping nothing, until it draws enough or reaches the live end.
    package func loadNewer() {
        guard case .loaded(let loaded) = storedContent, case .notAtLiveEnd = loaded.value.liveEdge, !holdsNewest(loaded.value) else {
            return
        }
        guard case .main = thread else {
            // A thread window that is not its newest was moved back holding `kept` drawn rows: it moves on keeping its
            // newest `kept` drawn rows, and its read gives the newest rows once fewer than a window follow.
            let cursors = loaded.value.cursors
            let starts = Self.drawnRowStarts(of: loaded.value)
            guard cursors.count >= query.parameters.rows.value else {
                return
            }
            let first = starts.count > TimelineRows.kept ? starts[starts.count - TimelineRows.kept] : TimelineRows.page.value
            guard first > 0, let anchor = Self.newerAnchor(in: cursors, at: first - 1) else {
                return
            }
            query.update(
                query.parameters.moved(to: anchor, rows: TimelineRows(reading: min(max(cursors.count - first + TimelineRows.page.value, TimelineRows.maximum.value), storedRowCap))))
            return
        }
        // A jump's window (opened around a message) that read fewer rows than it asked for under a gap, a `/context`
        // island between the gaps its answer leaves, waits for its gaps' fills: anchored on the message, it survives the
        // fill that merges its island into the room's sequence, where a move would anchor it on a cursor that merge
        // removes, and it read nothing (the list went blank after a jump: TimelineJumpServerTests, 2026-11-17). Any other
        // window under a gap grows, as one Show Older Messages moved onto the room's first stored rows under the gap at
        // its start must, to end in "Newer messages" (B29, 2026-11-18). Nothing is asked either until the older move the
        // list just asked for is read.
        let jumpUnderAGap =
            if case .around = query.parameters.anchor, case .gap = loaded.value.older { true } else { false }
        guard !(jumpUnderAGap && loaded.value.cursors.count < query.parameters.rows.value), olderMovedAt != windowReads else {
            return
        }
        if let next = newerWindow(of: loaded.value, parameters: query.parameters) {
            query.update(next)
        }
    }

    /// The main window `loadOlder()` asks for after the window of `output` read with `parameters` whose older history is
    /// stored, or nil when there is none: a window that draws more than `TimelineRows.kept` rows moves back keeping its
    /// oldest `kept` drawn rows; one that draws fewer grows from its own last row; the window grows by a page and as many
    /// stored rows again as drew nothing, up to `storedRowCap`. Nil only when a window that draws too few holds the cap:
    /// then the list shows the "Older messages" row (`windowEdges`).
    private func olderWindow(of output: TimelineOutput, parameters: TimelineParameters) -> TimelineParameters? {
        let cursors = output.cursors
        let starts = Self.drawnRowStarts(of: output)
        if starts.count > TimelineRows.kept {
            let end = starts[TimelineRows.kept]
            guard case .main(let cursor) = cursors[end] else {
                return nil
            }
            let drewNothing = end - TimelineRows.kept
            return parameters.moved(to: .before(cursor), rows: TimelineRows(reading: min(end + TimelineRows.page.value + drewNothing, storedRowCap)))
        }
        let rows = TimelineRows(reading: min(cursors.count + TimelineRows.page.value + (cursors.count - starts.count), storedRowCap))
        guard rows.value > cursors.count else {
            return nil
        }
        if Self.reachesLiveEnd(output.liveEdge) {
            var grown = parameters.moved(to: .liveEnd, rows: rows)
            if parameters.opening?.applied == .awaitingUnread {
                grown.opening = parameters.opening
            }
            return grown
        }
        guard case .main(let newest)? = cursors.last else {
            return nil
        }
        return parameters.moved(to: .before(newest), rows: rows, anchorRow: .included)
    }

    /// The main window `loadNewer()` asks for after the window of `output`, which does not reach the live end, or nil
    /// when there is none: nothing is stored after it, or a window that draws too few holds the cap (then the list shows
    /// the "Newer messages" row, `windowEdges`). As `olderWindow`, mirrored: a window that draws more than `kept` rows
    /// moves on keeping its newest `kept` drawn rows, one that draws fewer grows from its own first row.
    private func newerWindow(of output: TimelineOutput, parameters: TimelineParameters) -> TimelineParameters? {
        guard output.storedAfter else {
            return nil
        }
        let cursors = output.cursors
        let starts = Self.drawnRowStarts(of: output)
        if starts.count > TimelineRows.kept {
            let first = starts[starts.count - TimelineRows.kept]
            guard first > 0, case .main(let cursor) = cursors[first - 1] else {
                return nil
            }
            let drewNothing = cursors.count - first - TimelineRows.kept
            return parameters.moved(
                to: .after(cursor), rows: TimelineRows(reading: min(cursors.count - first + TimelineRows.page.value + drewNothing, storedRowCap)))
        }
        guard case .main(let oldest)? = cursors.first else {
            return nil
        }
        let rows = TimelineRows(reading: min(cursors.count + TimelineRows.page.value + (cursors.count - starts.count), storedRowCap))
        guard rows.value > cursors.count else {
            return nil
        }
        return parameters.moved(to: .after(oldest), rows: rows, anchorRow: .included)
    }

    /// The rows at the window's ends that move it on by a press (DESIGN 3.8.1): "Older messages" at the top when the
    /// window cannot grow or move toward older rows by scrolling (it holds `storedRowCap` stored rows and draws too few)
    /// while older events are stored, "Newer messages" at the bottom likewise toward newer rows while it does not reach
    /// the live end. Neither shows in a thread, or where nothing is stored beyond.
    package var windowEdges: WindowEdges {
        guard case .main = thread, case .loaded(let loaded) = content else {
            return WindowEdges(older: false, newer: false)
        }
        let output = loaded.value
        let parameters = query.parameters
        let older = output.older == .stored && olderWindow(of: output, parameters: parameters) == nil
        let newer: Bool =
            if case .notAtLiveEnd = output.liveEdge, output.storedAfter, case .main(_)? = output.cursors.last {
                newerWindow(of: output, parameters: parameters) == nil
            } else {
                false
            }
        return WindowEdges(older: older, newer: newer)
    }

    /// Reads past the cap toward older messages while keeping context below the pressed edge.
    package func showOlderStretch() {
        continueHistory(toward: .older)
    }

    /// Reads past the cap toward newer messages while keeping context above the pressed edge.
    package func showNewerStretch() {
        continueHistory(toward: .newer)
    }

    private func continueHistory(toward edge: WindowEdge) {
        guard case .main = thread, case .loaded(let loaded) = storedContent else {
            return
        }
        let cursors = loaded.value.cursors
        let starts = Self.drawnRowStarts(of: loaded.value)
        let keep = TimelineRows.kept - TimelineRows.page.value
        let anchor: TimelineAnchor
        let overlap: Int
        switch edge {
        case .older:
            guard case .main(let first)? = cursors.first else { return }
            anchor = .before(first)
            overlap = starts.count > keep ? starts[keep] : cursors.count
        case .newer:
            guard case .main(let last)? = cursors.last else { return }
            anchor = .after(last)
            overlap = starts.count > keep ? cursors.count - starts[starts.count - keep] : cursors.count
        }
        let next = query.parameters.moved(
            to: anchor, rows: TimelineRows(reading: storedRowCap), continuationOverlap: min(overlap, storedRowCap))
        guard next != query.parameters else {
            return
        }
        olderMovedAt = windowReads
        query.update(next)
    }

    /// The rows the newest stored events beyond a window that does not reach them show, newest last: what arrived
    /// while the reader reads older history, which the list counts for its new-messages pill.
    package var newestBeyond: [TimelineItem] {
        switch content {
        case .loaded(let loaded), .failedKeeping(let loaded, _): loaded.value.newestBeyond
        case .loading, .failed: []
        }
    }

    /// The kinds of activity lines the timeline leaves out (DESIGN 3.8.8).
    package var visibility: ActivityLineVisibility {
        query.parameters.visibility
    }

    /// Leaves out the activity lines `visibility` hides, when a choice changed (in Settings, in the conversation, or on
    /// another Mac): the window is read again once, from what the store holds, and the list applies it as one anchored
    /// update that keeps the row the person reads where it is (DESIGN 3.8.8.7). An unchanged visibility reads nothing.
    package func showActivity(_ visibility: ActivityLineVisibility) {
        guard query.parameters.visibility != visibility else {
            return
        }
        query.update(query.parameters.showing(visibility))
    }

    /// Shows the rows from the first unread message, as a conversation opened with unread messages shows them (the bar's
    /// words while the window holds rows away from the New line, R10).
    package func showFirstUnread() {
        guard case .main = thread else {
            return
        }
        setFocus(.none)
        query.update(query.parameters.moved(to: .readPosition, rows: .page))
    }

    /// Follows the live end once the viewport has reached it after opening at the read position.
    package func followLiveEndAfterOpening() {
        let parameters = query.parameters
        guard placedOpeningUnread, parameters.opening?.applied == .unread,
            case .loaded(let loaded) = content, Self.reachesLiveEnd(loaded.value.liveEdge)
        else {
            return
        }
        query.update(parameters.moved(to: .liveEnd, rows: parameters.rows))
    }

    /// Shows the newest rows again (Jump to Latest).
    package func jumpToLatest() {
        needsLatestPlacement = !holdsNewestRows
        setFocus(.none)
        query.update(query.parameters.moved(to: .liveEnd, rows: .page))
    }

    /// Shows the rows around `event` (a permalink, a search result), wherever the store placed it; an event the store
    /// has not placed is asked for once (DC 7.5), and a link to an edit centres the original. Focusing again on the
    /// event the window is already focused on reads again, so an event a failed request left unplaced is asked for
    /// once more rather than only at the next commit.
    package func focus(on event: EventId) {
        needsLatestPlacement = false
        focusRequest = .notAsked
        focusRetry = .armed
        setFocus(.placing(event))
        let focused = query.parameters.moved(to: .around(event), rows: .maximum)
        if focused == query.parameters {
            query.refresh()
        } else {
            query.update(focused)
        }
    }

    /// The user's Try Again after a focus failed: the focused event is asked for once more (DC 7.5).
    package func retryFocus() {
        guard case .around(let event) = query.parameters.anchor, storedFocus.failed(event) else {
            return
        }
        setFocus(.placing(event))
        refresh()
    }

    /// Jumps to the start of `day` in the formatter's calendar (DC 9.9): `/timestamp_to_event` in `direction` names an
    /// event, DC centres the nearest message, and the window shows the rows around it as `focus(on:)` would. Offered
    /// only where the account may jump to a date and its server advertises v1.6 (owner decision 15); otherwise nothing
    /// is asked and the state says it is not offered. A newer jump supersedes the answer of an older one.
    package func focus(at day: Date, direction: PaginationDirection) {
        dateJumps &+= 1
        let number = dateJumps
        lastDateJump = (day, direction)
        guard Self.offersJumpToDate(capabilities.current) else {
            setDateJump(.notOffered)
            return
        }
        guard let instant = Self.instant(atStartOf: day, in: formatter.calendar) else {
            setDateJump(.failed(.localFault))
            return
        }
        askDateJump(DateJumpRequest(day: day, instant: instant, direction: direction), number: number)
    }

    /// The day of the jump to a date the transcript is about now: the one being looked up, or the last one asked when
    /// it failed or found nothing (C-164: the transcript says which day it is finding).
    package var dateJumpDay: Date? {
        switch dateJump {
        case .resolving(let day), .waitingForOwner(let day), .noEventInDirection(let day): day
        case .failed: lastDateJump?.day
        case .idle, .landed, .outsideRange, .notOffered: nil
        }
    }

    /// Try Again after a jump to a date failed: asks for the same day once more; nothing when the last jump did not fail.
    package func retryDateJump() {
        guard case .failed = storedDateJump, let last = lastDateJump else {
            return
        }
        focus(at: last.day, direction: last.direction)
    }

    /// Resolves D51's The Very Beginning from the first server timestamp, without applying a local time zone.
    package func focusAtBeginning() {
        dateJumps &+= 1
        guard Self.offersJumpToDate(capabilities.current) else {
            setDateJump(.notOffered)
            return
        }
        let start = Date(timeIntervalSince1970: 0)
        lastDateJump = (start, .forward)
        askDateJump(DateJumpRequest(day: start, instant: ServerInstant(milliseconds: 0), direction: .forward), number: dateJumps)
    }

    /// Reads again at the next frame (after a failure); a focused event still not placed is asked for again.
    package func refresh() {
        focusRequest = .notAsked
        if case .failed = threadStart {
            threadStart = .notAsked
        }
        query.refresh()
    }

    /// Whether `capabilities` let the account jump to a date: the account may use it (a guest may not, ES 1.4.7) and
    /// the server advertises v1.6, where `/timestamp_to_event` is stable; `org.matrix.msc3030` alone does not count.
    package static func offersJumpToDate(_ capabilities: AccountCapabilities) -> Bool {
        guard capabilities.availability(of: .jumpToDate) == .offered, case .known(let versions) = capabilities.versions else {
            return false
        }
        return versions.advertises(atLeast: MatrixVersion(major: 1, minor: 6))
    }

    /// The start of `day` in `calendar` as a server instant, or `nil` for a date beyond the millisecond range.
    private static func instant(atStartOf day: Date, in calendar: Calendar) -> ServerInstant? {
        let milliseconds = (calendar.startOfDay(for: day).timeIntervalSince1970 * 1_000).rounded(.down)
        return Int64(exactly: milliseconds).map(ServerInstant.init(milliseconds:))
    }

    /// Asks DC for jump `number`, unless a newer jump was asked since.
    private func askDateJump(_ request: DateJumpRequest, number: UInt64) {
        guard number == dateJumps else {
            return
        }
        setDateJump(.resolving(request.day))
        let pagination = pagination
        let room = room
        tasks.spawn { [weak self] in
            let result = await pagination.paginate(.focusDate(room, request.instant, request.direction))
            self?.dateJumped(result, request: request, number: number)
        }
    }

    /// Takes the answer of jump `number`: centres the message DC named, or shows why there is none.
    private func dateJumped(_ result: PaginationResult, request: DateJumpRequest, number: UInt64) {
        guard number == dateJumps else {
            return
        }
        guard case .focusedDate(let found) = result else {
            setDateJump(.failed(.outcomeUnknown))
            return
        }
        switch found {
        case .centred(let landing):
            let event = landing.placement.event
            switch landing.range {
            case .withinRange: setDateJump(.landed(event))
            case .outsideRange(let closest): setDateJump(.outsideRange(event, closest: closest))
            }
            land(on: event, number: number)
            focus(on: event)
        case .nothingShownNearby(let placement):
            setDateJump(.landed(placement.event))
            land(on: placement.event, number: number)
            focus(on: placement.event)
        case .noEventInDirection:
            setDateJump(.noEventInDirection(request.day))
        case .unavailable(.ownershipLost):
            setDateJump(.waitingForOwner(request.day))
            let pagination = pagination
            tasks.spawn { [weak self] in
                await pagination.untilOwned()
                self?.askDateJump(request, number: number)
            }
        case .unavailable(let failure):
            setDateJump(.failed(failure))
        case .notFound, .forbidden:
            setDateJump(.failed(.permanent))
        case .storeFailed:
            setDateJump(.failed(.storageTransient))
        }
    }

    /// Settles the focus from what the window read (DC 7.5): an event the store placed is placed, an edit whose original
    /// is placed re-anchors the window on the original, and an event the store has not placed is asked of DC, served
    /// from the store when it is placed in any sequence by then, otherwise one `/context` request whose island arrives
    /// as a commit, which the window then reads like any other change. Asked once per focus: a failed request is asked
    /// again by the next `focus(on:)`, `retryFocus()` or `refresh()`, once automatically when connectivity returns after
    /// an unavailable answer, and once as soon as this process owns the account after an answer that another process
    /// owns it; never by every commit.
    private func placeFocusedEvent(in output: TimelineOutput) {
        guard case .around(let event) = query.parameters.anchor, case .main = thread else {
            return
        }
        if let centred = output.focused {
            if centred != event {
                focusRequest = .asked(centred)
                setFocus(.placed(centred))
                query.update(query.parameters.moved(to: .around(centred), rows: .maximum))
            } else {
                setFocus(.placed(event))
            }
            return
        }
        guard focusRequest != .asked(event) else {
            return
        }
        focusRequest = .asked(event)
        setFocus(.placing(event))
        let pagination = pagination
        let room = room
        tasks.spawn { [weak self] in
            let result = await pagination.paginate(.focus(room, event))
            self?.focused(result, on: event)
        }
        bound(placing: event)
    }

    /// How long a linked message may be on its way before the transcript says it couldn't be loaded and offers Try Again:
    /// a request the network deadlines would end only minutes later never leaves "Loading the linked message…" up that
    /// long. An answer that comes later still places the message.
    package static let focusBound = Duration.seconds(20)

    /// Turns the focus on `event` from placing into unavailable once `focusBound` passed on the echo clock with no answer.
    private func bound(placing event: EventId) {
        let sleeper = ModelTasks(taskActivity: taskActivity)
        let clock = echoClock
        let deadline = clock.now().advanced(by: Self.focusBound)
        sleeper.spawn { [weak self] in
            do {
                try await clock.sleep(until: deadline)
            } catch {
                return
            }
            guard let self, case .placing(let placing) = self.storedFocus, placing == event else {
                return
            }
            self.setFocus(.unavailable(event, .outcomeUnknown))
        }
        focusBoundWake = sleeper
    }

    /// Takes DC's answer for `event`, unless the window has moved on to another anchor since (a stale answer). A
    /// placement of another event is an edit's original: the window re-anchors on it, so it is what the view centres.
    private func focused(_ result: PaginationResult, on event: EventId) {
        guard query.parameters.anchor == .around(event) else {
            return
        }
        guard case .focused(let found) = result else {
            setFocus(.unavailable(event, .outcomeUnknown))
            return
        }
        switch found {
        case .placed(let placement) where placement.event != event:
            focusRequest = .asked(placement.event)
            setFocus(.placed(placement.event))
            query.update(query.parameters.moved(to: .around(placement.event), rows: .maximum))
        case .placed:
            setFocus(.placed(event))
        case .notFound:
            setFocus(.notFound(event))
        case .forbidden:
            setFocus(.forbidden(event))
        case .unavailable(.ownershipLost):
            setFocus(.waitingForOwner(event))
            let pagination = pagination
            tasks.spawn { [weak self] in
                await pagination.untilOwned()
                self?.askFocusAgain(event, after: .waitingForOwner(event))
            }
        case .unavailable(let failure):
            setFocus(.unavailable(event, failure))
        case .storeFailed:
            setFocus(.storeFailed(event))
        }
    }

    /// Asks once more for `event` when the focus still stands at `state` on it.
    private func askFocusAgain(_ event: EventId, after state: EventFocus) {
        guard query.parameters.anchor == .around(event), storedFocus == state else {
            return
        }
        setFocus(.placing(event))
        focusRequest = .notAsked
        query.refresh()
    }

    /// Connectivity returned (the stream left `offline`): an unavailable focus is asked for once more, once per focus.
    private func connectivityReturned() {
        guard case .unavailable(let event, let failure) = storedFocus, failure != .ownershipLost, case .armed = focusRetry else {
            return
        }
        focusRetry = .spent
        askFocusAgain(event, after: storedFocus)
    }

    /// Asks DC to seed and fill the shown thread's order when the store holds none of it (DC 8.5 "First open"): the
    /// read shows no row and nothing before, which only a thread without a stored order does. Asked once per model;
    /// while another process owns the account, asked again once this process owns it.
    private func startThread(of output: TimelineOutput) {
        guard case .thread(let root) = thread, output.items.isEmpty, case .nothingStored = output.older, case .notAsked = threadStart,
            let target = try? VisibleItemTarget(Self.pageTarget)
        else {
            return
        }
        threadStart = .asked
        let pagination = pagination
        let room = room
        tasks.spawn { [weak self] in
            let result = await pagination.paginate(.threadStart(room, root: root, targetReplies: target))
            self?.threadStarted(result)
        }
    }

    /// Takes the end of a thread's first open: waits for ownership and asks again when another process owned the
    /// account; any other failure is asked again by `refresh()`. An answer or a failure reads the window again, so what
    /// waits on `canLoadOlder` looks once more even when the answer placed nothing.
    private func threadStarted(_ result: PaginationResult) {
        switch result {
        case .threadNotStarted(.ownershipLost):
            threadStart = .waitingForOwner
            let pagination = pagination
            tasks.spawn { [weak self] in
                await pagination.untilOwned()
                self?.threadStart = .notAsked
                self?.query.refresh()
            }
        case .threadNotStarted, .storeFailed, .threadFailing, .failing, .unavailable:
            threadStart = .failed
            query.refresh()
        case .paged, .nothingToFill, .focused, .focusedDate:
            threadStart = .answered
            query.rereadFromNow()
        }
    }

    /// Whether this thread window still waits for its thread's first open (DC 8.5) before it shows the replies the
    /// server holds: the window that opens a thread beside the conversation waits for it, within `threadRepliesWait`, so
    /// the panel's first frame has the replies (ledger B-11).
    package var waitsForThreadStart: Bool {
        switch content {
        case .loaded(let loaded): threadStartPending(loaded.value)
        case .loading, .failed, .failedKeeping: false
        }
    }

    /// Whether a thread window that shows nothing stored before its first row is still waiting for its first open
    /// (DC 8.5): about to ask (the read shows no row), asked, answered but not read since, or waiting for ownership.
    private func threadStartPending(_ output: TimelineOutput) -> Bool {
        guard case .thread = thread else {
            return false
        }
        switch threadStart {
        case .notAsked: return output.items.isEmpty
        case .asked, .answered, .waitingForOwner: return true
        case .settled, .failed: return false
        }
    }

    /// Replaces the focus state.
    private func setFocus(_ focus: EventFocus) {
        guard focus != storedFocus else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.focus) {
            storedFocus = focus
        }
    }

    /// Records that jump `number` landed on `event`.
    private func land(on event: EventId, number: UInt64) {
        registrar.withMutation(of: self, keyPath: \.dateJump) {
            storedDateLanding = DateJumpLanding(number: number, event: event)
        }
    }

    /// Replaces the jump-to-date state.
    private func setDateJump(_ jump: DateJump) {
        guard jump != storedDateJump else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.dateJump) {
            storedDateJump = jump
        }
    }

    /// Asks DC to fill `gap`, unless a backward request is in flight: a room gap through `/messages`, a thread gap
    /// through `/relations` (DC 8.5).
    private func requestHistory(_ gap: HistoryGap) {
        guard case .idle = storedBackward, let target = try? VisibleItemTarget(Self.pageTarget) else {
            return
        }
        setBackward(.loading(gap))
        let pagination = pagination
        tasks.spawn { [weak self] in
            let result = await pagination.paginate(gap.demand(target: target))
            self?.paginated(result, gap: gap)
        }
    }

    /// Takes the end of a history request; the pages themselves arrived as commits.
    private func paginated(_ result: PaginationResult, gap: HistoryGap) {
        setBackward(PaginationActivity.after(result, of: gap))
    }

    /// Replaces the backward request state.
    private func setBackward(_ activity: PaginationActivity) {
        registrar.withMutation(of: self, keyPath: \.backward) {
            storedBackward = activity
        }
    }

    /// Told after each read of the window is applied, in the turn its content changed.
    package var contentApplied: @MainActor () -> Void = {}

    /// Takes one application of the window's query.
    private func applied(_ application: QueryApplication<TimelineOutput>) {
        defer { contentApplied() }
        if case .answered = threadStart {
            threadStart = .settled
        }
        failedReadRetry = .notAsked
        let next = storedContent.applying(application, load: LoadedTimeline.init)
        if case .loaded(let loaded) = next, let placement = loaded.value.openingPlacement {
            query.parameters.opening?.apply(placement)
        }
        if case .failing = storedBackward, case .loaded(let loaded) = next, case .gap = loaded.value.older {
            setBackward(.idle)
        }
        registrar.withMutation(of: self, keyPath: \.content) {
            storedContent = next
        }
        windowReads &+= 1
        letGoOfPlacedEchoes(shownBy: next)
        if case .loaded(let loaded) = next, anchor == .liveEnd, let changed = query.watchCurrentOutput() {
            warm.remember(loaded, for: key, visibility: visibility, changed: changed)
        }
        if case .loaded(let loaded) = next {
            let output = loaded.value
            fetchMissingTargets(of: output.items + output.storedThreadReplies)
            resolveMentioned(loaded.value.unknownMentioned)
            placeFocusedEvent(in: loaded.value)
            startThread(of: loaded.value)
        }
        refreshFreshness()
    }

    /// The sends among `vanished` (echoes the send queue no longer lists) that the store placed and the window `shown`
    /// does not show yet: each kept as sent to its event until a window read at or after the version that placed it.
    /// A send deleted unsent is not placed and leaves at once.
    private static func stillPlacing(_ vanished: [OutgoingEchoItem], placed: PlacedSends, shown: TimelineContent) -> [PlacedEcho] {
        guard let version = placed.version else {
            return []
        }
        return vanished.compactMap { echo in
            guard let event = placed.events[echo.transaction] else {
                return nil
            }
            let kept = PlacedEcho(echo: echo.placed(as: event), version: version)
            return kept.isShown(by: shown) ? nil : kept
        }
    }

    /// Lets go of the placed sends `content`, a window just read, shows, and shows the echoes again when one went.
    private func letGoOfPlacedEchoes(shownBy content: TimelineContent) {
        let kept = placedEchoes.filter { !$0.isShown(by: content) }
        guard kept.count != placedEchoes.count else {
            return
        }
        let gone = Set(placedEchoes.map(\.echo.transaction)).subtracting(kept.map(\.echo.transaction))
        placedEchoes = kept
        recordedEchoes.removeAll { gone.contains($0.transaction) }
        showEchoes()
    }

    /// Asks the loader, once per person in this timeline, for the people its messages mention of whom the store holds
    /// nothing; the answer lands in the store, and the next read names their pills (owner report R14).
    private func resolveMentioned(_ people: [UserId]) {
        let fresh = people.filter { askedMentioned.insert($0).inserted }
        guard !fresh.isEmpty else {
            return
        }
        let events = self.events
        let room = room
        tasks.spawn {
            await events.resolveMentioned(fresh, in: room)
        }
    }

    /// Hands the reply targets the rows quote as missing and still to be fetched to `replyTargets`, which starts what is
    /// new, stops what the rows no longer quote, and tries one that could not be answered again at the best-effort
    /// backoff, capped at 600 s (DC 8.8): a quiet conversation's quote is never left missing for good, and never asked
    /// for in a flood. The answer arrives as a commit, which reads the rows again.
    private func fetchMissingTargets(of items: [TimelineItem]) {
        let room = room
        replyTargets.want(Set(Self.missingTargets(of: items).map { PinnedEventReference(room: room, event: $0) }))
    }

    /// The reply targets of `items` that are missing and need a fetch, each once, in row order, whatever the replying
    /// row's content kind (a text, media, sticker, location or poll reply).
    private static func missingTargets(of items: [TimelineItem]) -> [EventId] {
        var seen: Set<EventId> = []
        return items.compactMap { item -> EventId? in
            guard case .to(let quote) = item.content.reply, case .missing(let missing) = quote.target,
                missing.needsFetch, seen.insert(quote.event).inserted
            else {
                return nil
            }
            return quote.event
        }
    }

    /// Notes that the queue refused the person's Delete of `transaction` because it may already have been sent: its row
    /// says so and offers no Delete until it leaves the queue, and the echoes are read again at once.
    package func noteRefusedDelete(_ transaction: TransactionId) {
        refusedDeletes.insert(transaction)
        tasks.spawn { [weak self] in
            await self?.refreshEchoes()
        }
    }

    /// Reads the echoes and shows them unless a later read was shown first; while one is blocked by the trust policy,
    /// reads who it waits for too.
    private func refreshEchoes() async {
        lastEchoRead &+= 1
        let number = lastEchoRead
        let items: [OutgoingItem]
        do throws(StoreFailure) {
            items = try await echoSource.echoes(in: room)
        } catch {
            return
        }
        refusedDeletes.formIntersection(items.map(\.transaction))
        let local = items.filter { Self.matches($0.thread, in: thread) }
        let records = local.isEmpty ? [] : await Self.records(for: local, refused: refusedDeletes, editsFrom: items)
        let current = Set(records.map(\.transaction))
        // `recordedEchoes` already lists the placed echoes kept by the read before: each send once, or a placed send
        // would be kept twice and listed twice until the window shows its event.
        var listed = Set<TransactionId>()
        let vanished = (recordedEchoes + placedEchoes.map(\.echo)).filter { !current.contains($0.transaction) && listed.insert($0.transaction).inserted }
        let placed: PlacedSends
        do throws(StoreFailure) {
            placed = vanished.isEmpty ? PlacedSends(events: [:], version: nil) : try await echoSource.placed(Set(vanished.map(\.transaction)), in: room)
        } catch {
            placed = PlacedSends(events: [:], version: nil)
        }
        let threadUploads =
            thread == .main
            ? items.filter { $0.thread != .main && cardSends.contains($0.transaction) }.compactMap(Self.echo).filter { Self.isUploading($0.phase) } : []
        let held = records.contains { $0.phase == .blocked(.trustPolicy) } ? await HeldSendNames(room: room, account: ownUser, reader: reader).current() : []
        guard number > shownEchoRead else {
            return
        }
        shownEchoRead = number
        placedEchoes = Self.stillPlacing(vanished, placed: placed, shown: content)
        if !placedEchoes.isEmpty {
            // The window reads again at or after the version that placed them, so it shows their events under their
            // transactions' names and they leave in the same frame; nothing else may read the window soon.
            query.refresh()
        }
        recordedEchoes = placedEchoes.map(\.echo) + records
        // A waiter whose echo a read started after it no longer finds (withdrawn, gone without a row) runs now.
        let stillListed = Set(recordedEchoes.map(\.transaction))
        let gone = drawWaiters.filter { $0.value.read < number && !stillListed.contains($0.key) }
        for (transaction, waiter) in gone {
            drawWaiters[transaction] = nil
            waiter.action()
        }
        // A noted send stays while it is not recorded yet or goes into a thread on its way; a main one, or one done, leaves.
        cardSends = cardSends.filter { transaction in
            guard let item = items.first(where: { $0.transaction == transaction }) else {
                return true
            }
            return item.thread != .main && Self.isOnItsWay(item.phase)
        }
        recordedThreadUploads = threadUploads
        heldBy = held
        stampEchoes(from: local)
        followUploads()
        showEchoes()
    }

    /// Keep a send's original time while it is in the room, falling back
    /// to first display for records with no usable submission time.
    private func stampEchoes(from items: [OutgoingItem]) {
        // A room or thread can reopen while the send is still waiting. Give
        // its first local reading the age already recorded by the queue.
        for item in items where echoReadings[item.transaction] == nil {
            guard let sent = item.submittedAt else { continue }
            let now = echoClock.reading()
            guard sent.milliseconds > 0, sent < now.wall else { continue }
            echoReadings[item.transaction] = EchoClockReading(wall: sent, steady: now.steady?.advanced(by: now.wall.duration(to: sent)))
        }
        var readings: [TransactionId: EchoClockReading] = [:]
        for echo in recordedEchoes {
            if let known = echoReadings[echo.transaction] {
                readings[echo.transaction] = known
            } else if echo.kind != .edit {
                // A failed edit can first become visible long after the message.
                // Reopening the room is not the time the person edited it.
                readings[echo.transaction] = echoClock.reading()
            }
        }
        echoReadings = readings
    }

    /// The send's stamp follows adjustments to the Mac's clock while it is visible.
    private func stamp(of transaction: TransactionId) -> EchoStamp? {
        echoReadings[transaction].map { reading in
            let instant = echoClock.wallTime(of: reading)
            return EchoStamp(instant: instant, time: formatter.time(of: instant), day: try? formatter.dayStamp(of: instant))
        }
    }

    /// Follows the transfer board for each echo uploading now and lets go of the others (ES 1.3.8, DESIGN 3.12.1): an
    /// echo's two files are followed from the first read that finds it `uploading` until a read finds it in another phase
    /// or gone, and each read rebases its counts on the figure its row records now.
    private func followUploads() {
        var uploading: [TransactionId: UploadBytes] = [:]
        for echo in recordedEchoes + recordedThreadUploads {
            if case .uploading(let done, let total) = echo.phase {
                uploading[echo.transaction] = UploadBytes(done: done, total: total)
            }
        }
        uploads = uploads.filter { uploading[$0.key] != nil }
        for (transaction, recorded) in uploading {
            if var follow = uploads[transaction] {
                follow.counts.rebase(on: recorded)
                uploads[transaction] = follow
            } else {
                uploads[transaction] = startFollowing(transaction, recorded: recorded)
            }
        }
    }

    /// Starts following both files of `transaction`'s upload on the board (the thumbnail's transfer never reports for an
    /// item without one), under a task root of their own that the follow's removal cancels.
    private func startFollowing(_ transaction: TransactionId, recorded: UploadBytes) -> UploadFollow {
        let followers = ModelTasks(taskActivity: taskActivity)
        let source = uploadSource
        for part in [TransferPart.thumbnail, .original] {
            let transfer = TransferID.outgoing(transaction, part: part)
            followers.spawn { [weak self] in
                await source.forwardSentBytes(of: transfer) { sent in
                    self?.uploaded(sent, of: part, for: transaction)
                }
            }
        }
        return UploadFollow(counts: LiveUploadCounts(recorded: recorded), followers: followers)
    }

    /// Takes the board's newest count of one file of an uploading echo and shows the echo's new figure.
    private func uploaded(_ sent: Int64, of part: TransferPart, for transaction: TransactionId) {
        guard var follow = uploads[transaction] else {
            return
        }
        follow.counts.record(sent, of: part)
        uploads[transaction] = follow
        showEchoes()
    }

    /// Shows the recorded echoes, each uploading one with its live figure, when the rows changed.
    private func showEchoes() {
        let now = echoClock.now()
        var nextLook: ServerInstant?
        let rows = recordedEchoes.map { recorded -> TimelineItem in
            var echo = recorded
            echo.stamp = stamp(of: echo.transaction)
            let held = echo.phase == .blocked(.trustPolicy) ? heldBy : []
            echo.heldBy = held.map(\.name)
            echo.heldPeople = held
            if Self.takesPendingLook(echo), let stamp = echo.stamp {
                let due = stamp.instant.advanced(by: Self.pendingLookDelay)
                if due <= now {
                    echo.pendingLook = .shown
                } else {
                    nextLook = min(nextLook ?? due, due)
                }
            }
            let shown = uploads[echo.transaction].map { echo.showing($0.counts.shown) } ?? echo
            return TimelineItem(id: .item(.outgoing(echo.transaction)), content: .outgoing(shown))
        }
        wakeForPendingLook(at: nextLook)
        let threadRows = recordedThreadUploads.map { recorded in
            let shown = uploads[recorded.transaction].map { recorded.showing($0.counts.shown) } ?? recorded
            return TimelineItem(id: .item(.outgoing(recorded.transaction)), content: .outgoing(shown))
        }
        let cardUploads = rows.filter(isOwnUpload) + threadRows
        if cardUploads != storedCardUploads {
            registrar.withMutation(of: self, keyPath: \.cardUploads) {
                storedCardUploads = cardUploads
            }
        }
        guard rows != storedEchoes else {
            echoesRead = true
            return
        }
        moveToLatestForSend(gaining: rows)
        registrar.withMutation(of: self, keyPath: \.echoes) {
            storedEchoes = rows
        }
    }

    /// This window's own message box is about to submit `transactions` (its text, its files): their echoes are this
    /// window's sends.
    package func noteBoxSends(_ transactions: some Sequence<TransactionId>) {
        boxSends.formUnion(transactions)
        tasks.spawn { [weak self] in
            await self?.refreshEchoes()
        }
    }

    /// A box send whose inbox write failed: the echo drawn from memory goes with the next read.
    package func noteBoxSendNotRecorded(_ transaction: TransactionId) {
        drawWaiters[transaction] = nil
        tasks.spawn { [weak self] in
            await self?.refreshEchoes()
        }
    }

    /// Runs `drawn` once the list has drawn the echo of `send`, in that update; false when this timeline draws no row for
    /// it (a reply into a thread from the main timeline, a reaction).
    package func whenEchoDrawn(of send: SendRoomEventCommand, _ drawn: @escaping @MainActor () -> Void) -> Bool {
        guard Self.drawsRow(send.kind), Self.matches(send.thread, in: thread) else {
            return false
        }
        drawWaiters[send.transaction] = EchoDrawWaiter(read: lastEchoRead, action: drawn)
        return true
    }

    /// A short upload can finish local recording before the list sees its first row.
    /// Use the same draw acknowledgement as text, without holding up the send queue.
    package func whenRecordedFileDraws(_ file: TransactionId, _ drawn: @escaping @MainActor () -> Void) {
        let before = lastEchoRead
        drawWaiters[file] = EchoDrawWaiter(read: before, action: drawn)
        tasks.spawn { [weak self] in
            guard let self else { return }
            await self.refreshEchoes()
            if self.shownEchoRead <= before {
                // A failed read must not keep a submitted file in the composer.
                self.drawWaiters.removeValue(forKey: file)?.action()
            }
        }
    }

    /// The box sends whose echo rows the list has not drawn yet.
    package var echoesAwaitingDraw: Set<TransactionId> {
        Set(drawWaiters.keys)
    }

    /// The list drew `rows`: the waiters of the echoes among them run.
    package func echoesDrawn(_ rows: [TimelineItem]) {
        guard !drawWaiters.isEmpty else {
            return
        }
        for row in rows {
            guard case .item(.outgoing(let transaction)) = row.id, let waiter = drawWaiters.removeValue(forKey: transaction) else {
                continue
            }
            waiter.action()
        }
    }

    /// A send made from this window's own message box while the window does not hold the newest rows (a conversation
    /// opened at its first unread message, a window around a linked message) takes the window to its newest rows,
    /// where the send's row shows (R10, as Slack does). Any other new message of the room's outbox (a reply typed into a
    /// notification banner, a message a connected program sends) leaves the person reading where they are.
    private func moveToLatestForSend(gaining rows: [TimelineItem]) {
        defer { echoesRead = true }
        guard echoesRead, case .main = thread, case .loaded(let loaded) = storedContent, !holdsNewest(loaded.value) else {
            return
        }
        let before = Set(storedEchoes.map(\.id))
        let ownBox = boxSends.union(cardSends)
        guard rows.contains(where: { row in
            guard !before.contains(row.id), case .item(.outgoing(let transaction)) = row.id else {
                return false
            }
            return ownBox.contains(transaction)
        }) else {
            return
        }
        jumpToLatest()
    }

    /// A send or an explicit jump requested a different page. Follow the bottom when the newest
    /// rows arrive, even if that page overlaps the one the reader was looking at.
    package private(set) var needsLatestPlacement = false

    /// The list followed the newest rows after a jump or a send.
    package func placedLatest() {
        needsLatestPlacement = false
    }

    /// Whether `item` is an echo uploading now that this timeline's card sent: any of the main timeline's, or one of a
    /// thread's that the thread's card noted.
    private func isOwnUpload(_ item: TimelineItem) -> Bool {
        guard case .outgoing(let echo) = item.content, Self.isUploading(echo.phase) else {
            return false
        }
        return thread == .main || cardSends.contains(echo.transaction)
    }

    /// Whether `phase` is an upload running.
    private static func isUploading(_ phase: OutgoingPhase) -> Bool {
        if case .uploading = phase {
            true
        } else {
            false
        }
    }

    /// Whether an echo in `phase` is being sent now: queued, waiting, uploading or sending.
    private static func isOnItsWay(_ phase: OutgoingPhase) -> Bool {
        switch phase {
        case .queued, .waiting, .uploading, .sending: true
        case .sent, .blocked, .failed, .withdrawn: false
        }
    }

    /// How long an echo on its way stays as it is before it takes the pending look and "Sending…" (DESIGN 3.12.2).
    package static let pendingLookDelay: Duration = .seconds(2)

    /// Ordinary uploads show their progress bar. A suspended upload shares the wait's two-second grace.
    static func takesPendingLook(_ echo: OutgoingEchoItem) -> Bool {
        switch (echo.phase, echo.queue) {
        case (.queued, _), (.sending, _), (.waiting, _), (.uploading, .parked(.accountRestricted)): true
        default: false
        }
    }

    /// Sleeps on the echo clock until `instant`, when the next echo takes the pending look, and shows the echoes again
    /// then; a wake for another instant is cancelled, and none is kept while no echo waits for its look.
    private func wakeForPendingLook(at instant: ServerInstant?) {
        if case .at(let current, _) = pendingLookWake, current == instant {
            return
        }
        guard let instant else {
            pendingLookWake = .none
            return
        }
        let sleeper = ModelTasks(taskActivity: taskActivity)
        let clock = echoClock
        sleeper.spawn { [weak self] in
            do {
                try await clock.sleep(until: instant)
            } catch {
                return
            }
            guard let self, case .at(let current, _) = self.pendingLookWake, current == instant else {
                return
            }
            self.pendingLookWake = .none
            self.showEchoes()
        }
        pendingLookWake = .at(instant, sleeper)
    }

    private static func matches(_ sent: SendThread, in thread: ThreadSelection) -> Bool {
        switch (sent, thread) {
        case (.main, .main): true
        case (.thread(let root), .thread(let shown)): root == shown
        case (.main, .thread), (.thread, .main): false
        }
    }

    /// Parse HTML off the UI executor. A sent message may be corrected before sync places it.
    /// The queue is in submission order, and an edit of a thread reply travels on the main lane.
    @concurrent private static func records(
        for items: [OutgoingItem], refused: Set<TransactionId>, editsFrom room: [OutgoingItem]
    ) async -> [OutgoingEchoItem] {
        var revisions: [SendTarget: JSONObject] = [:]
        for edit in room where edit.kind == .edit {
            switch (edit.phase, edit.queue) {
            case (.failed, _), (.blocked, _), (.withdrawn, _), (_, .parked(.noConnection)): continue
            default: break
            }
            if case .object(let text)? = edit.content["m.new_content"] {
                revisions[edit.target] = text
            }
        }
        return items.compactMap { item in
            guard var echo = echo(item) else { return nil }
            if item.kind == .edit {
                // A refused correction no longer replaces the message. Keep its own text
                // available to copy even when the original is outside the loaded history.
                if case .object(let revision)? = item.content["m.new_content"] {
                    if case .string(let body)? = revision["body"] { echo.body = UserText(body) }
                    if let json = try? JSONDocument.parse(JSONValue.object(revision).encoded()),
                        let message = try? RoomMessageContent(json: json.root) {
                        echo.document = RichContent.document(for: message)
                    }
                }
            } else if item.kind == .message {
                let delivered: JSONObject? = if case .sent(let event) = item.phase { revisions[.event(event)] } else { nil }
                let content = delivered ?? revisions[.pending(item.transaction)] ?? item.content
                echo.recorded = item.source != .submitted
                if let json = try? JSONDocument.parse(JSONValue.object(content).encoded()),
                   let message = try? RoomMessageContent(json: json.root) {
                    let document = RichContent.document(for: message)
                    echo.body = EventClassifier.editingBody(of: message)
                    echo.document = document
                    echo.editingMentions = EventClassifier.mentions(of: message, document: document)
                    echo.style = Self.style(of: content)
                }
            }
            if refused.contains(echo.transaction) {
                echo.deleteRefused = .tooLate
                echo.withdrawal = .tooLate
            }
            return echo
        }
    }

    nonisolated private static func style(of content: JSONObject) -> MessageStyle {
        switch content["msgtype"] {
        case .string("m.notice")?: .notice
        case .string("m.emote")?: .emote
        default: .text
        }
    }

    /// Whether an outgoing item of `kind` shows as a row of its own.
    private static func drawsRow(_ kind: OutgoingKind) -> Bool {
        switch kind {
        case .message, .media, .sticker, .poll, .location: true
        case .stateChange, .reaction, .edit, .redaction, .callSignal, .verification, .pollResponse, .pollEnd: false
        }
    }

    /// The echo of an outgoing item that shows as a row: messages, media, stickers and polls; reactions, edits and
    /// redactions show on the rows they change instead, and verification events through their flow (EI 1.24).
    nonisolated private static func echo(_ item: OutgoingItem) -> OutgoingEchoItem? {
        switch item.kind {
        case .message, .media, .sticker, .poll, .location:
            // A poll start has no `body`: its echo shows its text fallback, the question and the numbered answers.
            let bodyKey: JSONKey = item.kind == .poll ? "org.matrix.msc1767.text" : "body"
            let body: UserText? = if case .string(let text)? = item.content[bodyKey] { UserText(text) } else { nil }
            var echo = OutgoingEchoItem(transaction: item.transaction, kind: item.kind, body: body, phase: item.phase, queue: item.queue)
            echo.media = EchoMedia.of(kind: item.kind, content: item.content)
            echo.placement = MessagePlacement.of(outgoing: item.content)
            echo.withdrawal = item.withdrawal
            echo.writtenInOlderVersion = item.writtenInOlderVersion
            return echo
        case .stateChange:
            // A room act held for want of a connection: its line in the conversation where it was made.
            guard let act = item.heldAct else {
                return nil
            }
            var echo = OutgoingEchoItem(transaction: item.transaction, kind: item.kind, body: nil, phase: item.phase, queue: item.queue)
            echo.heldAct = act
            echo.withdrawal = item.withdrawal
            return echo
        case .edit:
            switch item.phase {
            case .blocked, .failed:
                return OutgoingEchoItem(transaction: item.transaction, kind: item.kind, body: nil, phase: item.phase, queue: item.queue)
            case .queued, .waiting, .uploading, .sending, .sent, .withdrawn: return nil
            }
        case .reaction, .redaction, .callSignal, .verification, .pollResponse, .pollEnd:
            return nil
        }
    }

    /// The anchor of the window just before the row at `index` of the window (clamped to its last row): before its
    /// main-sequence cursor, or before its key in a thread's order.
    private static func olderAnchor(in cursors: [RowCursorPosition], at index: Int) -> TimelineAnchor? {
        guard !cursors.isEmpty else {
            return nil
        }
        switch cursors[min(index, cursors.count - 1)] {
        case .main(let cursor): return .before(cursor)
        case .thread(let key): return .threadBefore(key)
        }
    }

    /// The anchor of the window just after the row at `index` of the window (clamped to its last row).
    private static func newerAnchor(in cursors: [RowCursorPosition], at index: Int) -> TimelineAnchor? {
        guard !cursors.isEmpty else {
            return nil
        }
        switch cursors[min(index, cursors.count - 1)] {
        case .main(let cursor): return .after(cursor)
        case .thread(let key): return .threadAfter(key)
        }
    }

    /// Shows the board's freshness when it changed; leaving `offline` is connectivity returning.
    private func refreshFreshness() {
        let current = board.freshness(of: account)
        guard current != storedFreshness else {
            return
        }
        let wasOffline = storedFreshness == .offline
        registrar.withMutation(of: self, keyPath: \.freshness) {
            storedFreshness = current
        }
        if wasOffline {
            connectivityReturned()
        }
    }
}

extension TimelineContext {
    /// This device of the account as EI names it.
    package var own: OwnDevice {
        OwnDevice(user: ownUser, device: ownDevice, account: account)
    }
}

/// Whether a timeline asked DC to place the event it is focused on (DC 7.5).
private enum FocusRequest: Equatable {
    /// Not asked since the last focus or refresh.
    case notAsked
    case asked(EventId)
}

/// Where a window's focus on an event stands (DC 7.5), for the surface to render (W14.5) and the navigation to watch.
nonisolated package enum EventFocus: Sendable, Equatable {
    /// The window is not focused on an event.
    case none
    /// DC was asked to place the event, or the window is reading it.
    case placing(EventId)
    /// Another process owns the account: the request waits and is asked once this process owns it (ES 1.3.7).
    case waitingForOwner(EventId)
    /// The event to centre on is placed: the event asked for, or the original when the link named an edit.
    case placed(EventId)
    /// The server does not have the event, or it is not in the room.
    case notFound(EventId)
    /// The server refused it (history visibility).
    case forbidden(EventId)
    /// The request failed with this class; asked again when connectivity returns and by `retryFocus()`.
    case unavailable(EventId, FailureClass)
    /// The store could not be read or written.
    case storeFailed(EventId)

    /// The event the window centres, while the focus is placed.
    package var placedEvent: EventId? {
        if case .placed(let event) = self { event } else { nil }
    }

    /// Whether the focus on `event` ended without placing it.
    func failed(_ event: EventId) -> Bool {
        switch self {
        case .notFound(let failed), .forbidden(let failed), .unavailable(let failed, _), .storeFailed(let failed), .waitingForOwner(let failed):
            failed == event
        case .none, .placing, .placed:
            false
        }
    }
}

/// Whether an unavailable focus may still be asked again automatically when connectivity returns.
private enum FocusRetry {
    /// Once more.
    case armed
    /// Already asked again for this focus.
    case spent
}

/// Where a jump to date stands (DC 9.9), for the surface's sheet (W14.5).
nonisolated package enum DateJump: Sendable, Equatable {
    /// No jump asked.
    case idle
    /// The jump to this day is being resolved.
    case resolving(Date)
    /// The window is focused on this message, within a day of the day's start.
    case landed(EventId)
    /// The window is focused on this message, the closest in that direction, sent at `closest`, more than a day away.
    case outsideRange(EventId, closest: ServerInstant)
    /// No message lies on that side of the day (`M_NOT_FOUND`).
    case noEventInDirection(Date)
    /// Another process owns the account: the jump to this day is asked once this process owns it.
    case waitingForOwner(Date)
    /// The jump failed with this class; jumping again asks again.
    case failed(FailureClass)
    /// The account may not jump to a date here (a guest, or a server below v1.6): nothing was asked.
    case notOffered
}

/// A jump to date that landed: its number among the model's jumps and the message it landed on.
nonisolated package struct DateJumpLanding: Sendable, Equatable {
    package let number: UInt64
    /// The message it landed on.
    package let event: EventId
}

/// One jump to date asked.
private struct DateJumpRequest: Sendable {
    /// The day the user chose.
    let day: Date
    /// The start of that day.
    let instant: ServerInstant
    /// Which way from it.
    let direction: PaginationDirection
}

/// One uploading echo's live counts and the task root of the followers that keep them: dropping it from the model
/// cancels them, so no follower outlives its echo's `uploading` phase.
private struct UploadFollow {
    /// The counts of the echo's files over its recorded figure.
    var counts: LiveUploadCounts
    /// The followers of its two files on the board.
    let followers: ModelTasks
}

/// The wake of the next echo to take the pending look (DESIGN 3.12.2).
private enum PendingLookWake {
    /// No echo waits for its look.
    case none
    /// The task sleeping on the echo clock until the instant, which its removal cancels.
    case at(ServerInstant, ModelTasks)
}

/// Whether a timeline can still bring older rows into its window (`TimelineModel.olderRows`).
package enum OlderRows: Sendable, Equatable {
    /// It can: they are being read, filled or asked for, or the window can move back.
    case coming
    /// It cannot: the window holds the first row it can show.
    case none
    /// The request that would bring them failed; `retryOlder()` asks again.
    case failed
}

/// Whether `TimelineModel.retryOlder()` asked the window's failed read again (Show Original).
private enum FailedReadRetry: Equatable {
    /// Not asked, or its answer was applied.
    case notAsked
    /// Asked; the read's answer is not applied yet.
    case asked
}

/// Whether a thread view asked DC to seed and fill its thread's order (DC 8.5 "First open").
private enum ThreadStartRequest: Equatable {
    /// Not asked.
    case notAsked
    /// Asked; DC's answer is pending.
    case asked
    /// DC placed what it found; the read that shows it is not applied yet.
    case answered
    /// DC's answer is placed and a read after it applied: the window shows what the first open brought.
    case settled
    /// Another process owned the account; asked again once this process owns it.
    case waitingForOwner
    /// The seed or the fill failed; `refresh()` asks again.
    case failed
}

/// Everything a timeline of one account reads from: built once per account by the composition root.
package struct TimelineContext {
    package let account: AccountKey
    package let ownUser: UserId
    /// This device, whose trust decides the authenticity decrypted rows carry (EI 1.23).
    package let ownDevice: DeviceId
    /// The reader hop.
    package let reader: any SnapshotReading
    /// The account store's change feed.
    package let feed: ChangeFeed
    /// Where frames come from.
    package let scheduler: any FrameScheduling
    /// Where history is asked for.
    package let pagination: any PaginationRequesting
    /// Where reply targets the store lacks are fetched by ID.
    package let events: any EventFetching
    /// The clock a reply target's failed fetch waits on before it is asked again: the environment's continuous clock.
    package let retryClock: any Clock<Duration>
    /// Where echoes are read.
    package let echoes: any EchoSource
    /// The freshness reports.
    package let freshness: FreshnessBoard
    /// The warm windows of recently shown rooms.
    package let warm: WarmTimelines
    /// The formatter of times and days.
    package let formatter: TimeFormatter
    /// What the account may do (ES 1.4.7): the rows offer only the actions it allows.
    package let capabilities: LiveCapabilities
    /// Where the echoes' uploads count their bytes: the process's transfer board in the app's composition.
    package let uploads: any UploadProgressSource
    /// The clock a new echo is stamped with: the system's wall clock unless a test gives its own.
    package let clock: any EchoClock
    /// Whether Forward… has a conversation to send to (DESIGN.md 3.8.5): the account's one live answer, which every
    /// timeline of the account reads, so opening a room reads nothing more for it (ES-B3); with none, the rows offer
    /// Forward…, as an unknown answer hides nothing.
    package let forwarding: ForwardReachModel?
    /// The most stored rows a window grows to while they draw too few rows: `TimelineRows.storedCap`, unless a test copy
    /// was given a smaller cap (`FABRIC_SUITE_WINDOW_CAP`), so a row reaches a window's ends with a short stretch.
    package let storedRowCap: Int

    /// A context from its parts; a full account's unless `capabilities` says otherwise, with no live upload counts (the
    /// echoes show the figures their rows record) unless `uploads` gives the process's board, no Forward… reach unless
    /// `forwarding` gives the account's, and the shipped window cap unless `storedRowCap` gives another.
    package init(
        account: AccountKey, ownUser: UserId, ownDevice: DeviceId, reader: any SnapshotReading, feed: ChangeFeed, scheduler: any FrameScheduling,
        pagination: any PaginationRequesting, events: any EventFetching, retryClock: any Clock<Duration>, echoes: any EchoSource, freshness: FreshnessBoard,
        warm: WarmTimelines, formatter: TimeFormatter, capabilities: LiveCapabilities = LiveCapabilities(.member),
        uploads: any UploadProgressSource = NoUploadProgress(), clock: any EchoClock = SystemEchoClock(), forwarding: ForwardReachModel? = nil,
        storedRowCap: Int = TimelineRows.storedCap
    ) {
        self.storedRowCap = storedRowCap
        self.clock = clock
        self.retryClock = retryClock
        self.forwarding = forwarding
        self.capabilities = capabilities
        self.uploads = uploads
        self.account = account
        self.ownUser = ownUser
        self.ownDevice = ownDevice
        self.reader = reader
        self.feed = feed
        self.scheduler = scheduler
        self.pagination = pagination
        self.events = events
        self.echoes = echoes
        self.freshness = freshness
        self.warm = warm
        self.formatter = formatter
    }
}

/// Where a timeline reads the time it stamps a new echo with (DESIGN C40): the instant stands in for the echo's
/// `origin_server_ts`, so the echo runs with the rows above it, and gets its day's divider, as its placed event will.
package protocol EchoClock: Sendable {
    /// Search resolves relative dates on its reader using the same clock as the timeline.
    nonisolated func now() -> ServerInstant
    /// Returns once the clock reads `instant` or later, which wakes an echo's pending look 2 s after it was first shown
    /// (DESIGN 3.12.2); throws when the task is cancelled, or at once from a clock that never reaches it.
    func sleep(until instant: ServerInstant) async throws
    /// A reading of the clock now, which `wallTime(of:)` turns into the wall time of that moment later: an echo's stamp
    /// is a reading, so it follows the clock when the user or NTP sets it.
    func reading() -> EchoClockReading
    /// The wall time, as the clock is set now, of the moment `reading` was taken: its wall time moved by however far the
    /// clock was set since. A clock nobody sets gives the reading's own wall time.
    func wallTime(of reading: EchoClockReading) -> ServerInstant
}

extension EchoClock {
    /// A reading of a clock nobody sets: its wall time alone.
    package func reading() -> EchoClockReading {
        EchoClockReading(wall: now(), steady: nil)
    }

    /// The reading's own wall time: the clock was never set since.
    package func wallTime(of reading: EchoClockReading) -> ServerInstant {
        reading.wall
    }
}

/// One reading of an echo clock: the wall time, and where a steady count that nobody sets stood then, when the clock
/// has one, so the moment can be told on the wall clock as it is set later.
nonisolated package struct EchoClockReading: Sendable, Hashable {
    /// The wall time read.
    package let wall: ServerInstant
    /// The steady count then (the process's continuous clock), nil for a clock that has none.
    package let steady: ContinuousClock.Instant?

    package init(wall: ServerInstant, steady: ContinuousClock.Instant?) {
        self.wall = wall
        self.steady = steady
    }
}

/// The system's wall clock: the echo clock of a timeline built outside the app's composition, which stamps echoes with
/// the Mac's time but never wakes their pending look.
nonisolated package struct SystemEchoClock: EchoClock {
    package init() {}

    /// The current wall-clock time in milliseconds since the Unix epoch.
    package func now() -> ServerInstant {
        ServerInstant(milliseconds: Int64((Date().timeIntervalSince1970 * 1_000).rounded()))
    }

    /// Never sleeps on real time (docs/TESTING.md 2): the sleep ends at once, so a timeline on this clock shows no
    /// pending look. The app's timelines wake it on the process's clock (`InstantEchoClock`).
    package func sleep(until instant: ServerInstant) async throws {
        throw CancellationError()
    }
}

package typealias TimelineContent = QueryContent<LoadedTimeline>

extension QueryContent where Value == LoadedTimeline {
    /// The names of the people the window's messages mention (`TimelineOutput.mentionedNames`), none while loading or
    /// after a first failure.
    package var mentionedNames: [UserId: UserText] {
        displayed?.value.mentionedNames ?? [:]
    }

    /// The rooms behind the aliases the window's messages link to (`TimelineOutput.mentionedRooms`), none while loading
    /// or after a first failure.
    package var mentionedRooms: [RoomAlias: RoomId] {
        displayed?.value.mentionedRooms ?? [:]
    }

    /// The window's rows, empty while loading or after a first failure.
    package var items: [TimelineItem] {
        displayed?.value.items ?? []
    }
}

/// A thread window's root as the window's reads give it.
package enum ThreadRootRead: Equatable {
    /// No read has given a window yet.
    case notRead
    /// The last read's root, nil when the store does not hold it.
    case read(TimelineItem?)
}

/// An initial snapshot and its original unread anchor, valid until a relevant change is published.
package struct PreparedTimelineOpening {
    package let key: TimelineKey
    fileprivate let parameters: TimelineParameters
    package let window: LoadedTimeline
    fileprivate let intro: TranscriptIntro?
    fileprivate var pending: (items: [OutgoingItem], records: [OutgoingEchoItem])?
    private let dirty: CommitLatch?

    fileprivate init(key: TimelineKey, parameters: TimelineParameters, window: LoadedTimeline, intro: TranscriptIntro?, dirty: CommitLatch?) {
        self.key = key
        self.parameters = parameters
        self.window = window
        self.intro = intro
        self.dirty = dirty
    }

    package var anchor: TimelineAnchor { parameters.anchor }
    package var isCurrent: Bool { dirty?.isSet != true }

    /// The selected room's snapshot can keep its New line while the sidebar acknowledges the read.
    package func keepUnreadBoundaryForSelection() {
        parameters.unread?.keepSelectedBoundary()
    }

    package func matches(_ key: TimelineKey, at anchor: TimelineAnchor, visibility: ActivityLineVisibility) -> Bool {
        self.key == key && parameters.anchor == anchor && parameters.visibility == visibility && isCurrent
    }
}

/// A window with the store version it reflects.
package typealias LoadedTimeline = Versioned<TimelineOutput>

/// Where a history request stands (the gap row's "Load missing messages" with progress, ES 1.8.5).
package enum PaginationActivity: Equatable {
    /// No request in flight.
    case idle
    /// Filling this gap.
    case loading(HistoryGap)
    /// The last request failed with this class; the next scroll asks again.
    case failing(HistoryGap, FailureClass)
    /// The server cannot fill this gap ("history unavailable here").
    case unavailable(HistoryGap)

    /// The state after a request into `gap` ended with `result`: idle unless the gap failed or cannot be filled.
    package static func after(_ result: PaginationResult, of gap: HistoryGap) -> PaginationActivity {
        switch result {
        case .paged, .nothingToFill, .focused, .focusedDate: .idle
        case .unavailable(let unavailable): .unavailable(.room(unavailable))
        case .failing(let failing, let failure): .failing(.room(failing), failure)
        case .threadFailing(let failing, let failure): .failing(.thread(failing), failure)
        case .threadNotStarted(let failure): .failing(gap, failure)
        case .storeFailed: .failing(gap, .storageTransient)
        }
    }
}

extension HistoryGap {
    /// The demand that fills this gap for a view that wants `target` more rows, met by a reader going `reading`: a room
    /// gap below what they read is paged forward from its older side where it can be, so its rows arrive right after
    /// what they read; any other backward from its newer side. A thread gap pages through `/relations` either way.
    package func demand(target: VisibleItemTarget, reading: ReadingDirection = .up) -> PaginationDemand {
        switch (self, reading) {
        case (.room(let gap), .up): .visibleGap(gap, targetVisibleItems: target)
        case (.room(let gap), .down): .visibleGapReadingDown(gap, targetVisibleItems: target)
        case (.thread(let gap), _): .threadGap(gap, targetReplies: target)
        }
    }
}

/// The way a reader meets a gap: scrolling up toward older rows (the gap above what they read) or down toward newer ones
/// (the gap below).
nonisolated package enum ReadingDirection: Sendable, Hashable {
    /// Toward older rows.
    case up
    /// Toward newer rows.
    case down
}

/// A send the store placed while the window shown does not show its event yet (`TimelineModel.placedEchoes`).
nonisolated private struct PlacedEcho {
    /// Its echo, sent to its event.
    let echo: OutgoingEchoItem
    /// The store version that placed it.
    let version: StoreVersion

    /// Whether `content` takes its place: a window that shows its row under either name, or one read at or after the
    /// version that placed it (which shows the event wherever it sits, or does not reach it).
    func isShown(by content: TimelineContent) -> Bool {
        switch content {
        case .loaded(let loaded), .failedKeeping(let loaded, _):
            guard loaded.version < version else {
                return true
            }
            return loaded.value.items.contains { $0.id == .item(.outgoing(echo.transaction)) }
        case .loading, .failed:
            return false
        }
    }
}

nonisolated extension OutgoingEchoItem {
    /// The echo as sent to `event`: what the send queue said of it once the server answered.
    func placed(as event: EventId) -> OutgoingEchoItem {
        var echo = OutgoingEchoItem(transaction: transaction, kind: kind, body: body, phase: .sent(event), queue: .finished, document: document)
        echo.stamp = stamp
        echo.editingMentions = editingMentions
        echo.media = media
        echo.placement = placement
        echo.withdrawal = withdrawal
        echo.deleteRefused = deleteRefused
        echo.heldAct = heldAct
        echo.style = style
        return echo
    }
}

/// What runs once the echo of a box send is drawn, and the number of the last echo read started when it was asked.
private struct EchoDrawWaiter {
    /// The echo read before which the send was announced.
    let read: UInt64
    /// What runs.
    let action: @MainActor () -> Void
}
