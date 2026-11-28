package import FabricAPI
package import FabricCore
internal import FabricProtocol
package import FabricSync
internal import Observation

/// The previews and peeks of a room the user has not joined (ES 1.8.1 room preview; `room_previews.md`, DC 9.9).
///
/// The model opens one target at a time. A newer `open` makes the older one stale, so the summary or peek of a
/// room the user already left behind never replaces what the pane shows (the sequence rule of Law 19). The
/// summary arrives first and the pane shows it at once; a world-readable room is then peeked and its events appear
/// below the summary. While the peek is shown the model follows the room, as `room_previews.md` asks of a client
/// viewing a room without joining it ("call GET /rooms/:room_id/initialSync, followed by GET /events"): it long-polls
/// `GET /events?room_id=&from=` with the `end` token of the previous answer (`peeking_events.yaml`: the `end` "should
/// be used in the next request to /events"), appends what arrives, and stops on `close()` or a newer `open`. A failed
/// poll keeps the events shown and tries again after a growing pause; a refusal ends the following. Everything is held
/// in memory: nothing is written to the account store, so a preview never touches the room's membership epochs.
///
/// ```swift
/// let preview = RoomPreviewModel(source: DirectoryReaderPreviews(reader: reader), time: time)
/// preview.open(.alias(alias), via: [])
/// ```
package final class RoomPreviewModel: Observable {
    /// Where summaries and peeks come from.
    private let source: any RoomPreviewing
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The tasks of the opens, counted in the census the model is given and tracked with its activity, so a composition
    /// on a manual clock waits for a summary or peek still on its way instead of resting before its answer
    /// (UNSTABLE-9).
    private let tasks: ModelTasks
    /// The task following the shown room through `GET /events`, cancelled by a newer open and by `close()`.
    private let following = ModelTasks()
    /// The following tasks that have not returned yet, cancelled ones included, counted here so that observers of
    /// `runningTasks` hear when a following starts and when it returns.
    private var followers = 0
    /// Times the pause after a failed poll.
    private let clock: OpenedClock
    /// The sequence of the newest open.
    private var newest: UInt64 = 0
    /// The target and its optional listed facts for a retry.
    private var request: (target: RoomOrAlias, via: [ServerName], listed: RoomPreviewSummary?)?
    /// The next unread batch when a follow request fails.
    private var retryToken: String?
    /// Whether a summary is already being read for the current request.
    private var readingSummary = false
    /// Whether a peek is already being read for the current request.
    private var readingPeek = false
    /// What the pane shows.
    private var storedState = RoomPreviewState.idle
    /// Answers that arrived for an older open and were not shown.
    private var storedDiscarded = 0

    /// A model reading through `source`, pausing after a failed poll on the continuous clock of `time` (backbone 3.7,
    /// CR-W13-41), its reads counted in `census` (the account's, whose activity a composition's clock tracks).
    package init(source: any RoomPreviewing, time: TimeSource, census: ResourceCensus = .standalone()) {
        self.source = source
        clock = .continuous(of: time)
        tasks = ModelTasks(census: census)
    }

    /// What the pane shows.
    package var state: RoomPreviewState {
        registrar.access(self, keyPath: \.state)
        return storedState
    }

    /// How many answers arrived for an older open and were not shown (tests and diagnostics).
    package var discardedResults: Int {
        registrar.access(self, keyPath: \.discardedResults)
        return storedDiscarded
    }

    /// The number of tasks still running, the following included until it returned (tests and diagnostics). Observers
    /// are told when a following starts and when it returns, so a driver without a view waits for the following to end
    /// instead of polling; the open's own tasks end with the state change that completes them.
    package var runningTasks: Int {
        registrar.access(self, keyPath: \.runningTasks)
        return tasks.count &+ followers
    }

    /// Opens `target`; `via` names servers to ask when the user's homeserver knows nothing of the room.
    package func open(_ target: RoomOrAlias, via: [ServerName], listed: RoomPreviewSummary? = nil) {
        request = (target, via, listed)
        readSummary()
    }

    /// Repeats the failed stage, keeping any summary and messages already on screen.
    package func retry() {
        switch storedState {
        case .failed:
            readSummary(keepShowing: true)
        case .showing(let preview):
            if preview.summaryFailure != nil {
                readSummary(keepShowing: true)
            } else if case .peekFailed = preview.content, !readingPeek {
                newest &+= 1
                readPeek(of: preview.summary, sequence: newest)
            } else if let retryToken {
                self.retryToken = nil
                newest &+= 1
                following.cancelAll()
                follow(preview.summary, sequence: newest, from: retryToken)
            }
        case .idle, .loading:
            break
        }
    }

    /// Starts the summary read and optionally leaves the last answer on the page.
    private func readSummary(keepShowing: Bool = false) {
        guard let (target, via, listed) = request, !keepShowing || !readingSummary else { return }
        readingSummary = true
        readingPeek = false
        newest &+= 1
        following.cancelAll()
        retryToken = nil
        let sequence = newest
        if !keepShowing { setState(.loading(target)) }
        let source = source
        tasks.spawn { [weak self] in
            let result: Result<RoomPreviewSummary, NetworkFailure>
            do throws(NetworkFailure) {
                result = .success(try await source.summary(of: target, via: via))
            } catch {
                result = .failure(error)
            }
            self?.summarised(target, listed: listed, sequence: sequence, result)
        }
    }

    /// Closes whatever is shown and makes every answer still on its way stale.
    package func close() {
        newest &+= 1
        following.cancelAll()
        request = nil
        retryToken = nil
        readingSummary = false
        readingPeek = false
        setState(.idle)
    }

    /// Takes a summary's end: shown only when it belongs to the newest open; a world-readable room is peeked next.
    private func summarised(_ target: RoomOrAlias, listed: RoomPreviewSummary?, sequence: UInt64, _ result: Result<RoomPreviewSummary, NetworkFailure>) {
        guard sequence == newest else {
            discard()
            return
        }
        readingSummary = false
        switch result {
        case .failure(let failure):
            if let listed {
                let previous: RoomPreviewContent
                if case .showing(let shown) = storedState {
                    previous = shown.content
                } else {
                    previous = .notPeekable
                }
                setState(.showing(UnjoinedRoomPreview(summary: listed, content: previous, summaryFailure: RoomPreviewFailure(failure))))
                switch previous {
                case .peeked(let peek):
                    if let end = peek.end { follow(listed, sequence: sequence, from: end) }
                case .notPeekable where listed.worldReadable, .peeking:
                    readPeek(of: listed, sequence: sequence)
                default:
                    break
                }
            } else {
                setState(.failed(target, RoomPreviewFailure(failure)))
            }
        case .success(let summary):
            guard summary.worldReadable else {
                setState(.showing(UnjoinedRoomPreview(summary: summary, content: .notPeekable)))
                return
            }
            if case .showing(let shown) = storedState, case .peeked(let peek) = shown.content, shown.summary.id == summary.id {
                setState(.showing(UnjoinedRoomPreview(summary: summary, content: .peeked(peek))))
                if let end = peek.end { follow(summary, sequence: sequence, from: end) }
                return
            }
            setState(.showing(UnjoinedRoomPreview(summary: summary, content: .peeking)))
            readPeek(of: summary, sequence: sequence)
        }
    }

    /// Reads the first batch of a world-readable room.
    private func readPeek(of summary: RoomPreviewSummary, sequence: UInt64) {
        readingPeek = true
        let source = source
        tasks.spawn { [weak self] in
            let peek: Result<RoomPeek, NetworkFailure>
            do throws(NetworkFailure) {
                peek = .success(try await source.peek(summary.id))
            } catch {
                peek = .failure(error)
            }
            self?.peeked(summary, sequence: sequence, peek)
        }
    }

    /// Takes a peek's end: shown only when it belongs to the newest open; a peek with an `end` token is then followed.
    private func peeked(_ summary: RoomPreviewSummary, sequence: UInt64, _ result: Result<RoomPeek, NetworkFailure>) {
        guard sequence == newest else {
            discard()
            return
        }
        readingPeek = false
        let summaryFailure: RoomPreviewFailure?
        if case .showing(let shown) = storedState {
            summaryFailure = shown.summaryFailure
        } else {
            summaryFailure = nil
        }
        switch result {
        case .success(let peek):
            setState(.showing(UnjoinedRoomPreview(summary: summary, content: .peeked(peek), summaryFailure: summaryFailure)))
            if let end = peek.end {
                follow(summary, sequence: sequence, from: end)
            }
        case .failure(let failure):
            let content = RoomPreviewContent.peekFailed(RoomPreviewFailure(failure))
            setState(.showing(UnjoinedRoomPreview(summary: summary, content: content, summaryFailure: summaryFailure)))
        }
    }

    /// Long-polls `GET /events` for the room of `summary` from `token` until the open of `sequence` is no longer the
    /// newest, the task is cancelled, or the following ends (a refusal, or an answer that gives no token to go on from).
    /// The task holds the model weakly between polls, so a model that goes away stops it.
    private func follow(_ summary: RoomPreviewSummary, sequence: UInt64, from token: String) {
        let source = source
        let clock = clock
        let room = summary.id
        let delays = Self.retryDelays
        countFollowers(by: 1)
        following.spawn { [weak self] in
            defer { self?.countFollowers(by: -1) }
            var token = token
            var pauses = delays[...]
            while !Task.isCancelled {
                let result: Result<RoomPeek, NetworkFailure>
                do throws(NetworkFailure) {
                    result = .success(try await source.peekNext(room, from: token))
                } catch {
                    result = .failure(error)
                }
                switch self?.followed(summary, sequence: sequence, after: token, result) ?? .stop {
                case .stop:
                    return
                case .continueFrom(let next):
                    token = next
                    pauses = delays[...]
                case .retry:
                    let pause = pauses.first ?? .seconds(60)
                    if pauses.count > 1 {
                        pauses = pauses.dropFirst()
                    }
                    do throws(CancellationError) {
                        try await clock.sleep(for: pause)
                    } catch {
                        return
                    }
                }
            }
        }
    }

    /// Takes one poll's answer for the open of `sequence`, asked from `token`: new events are appended to the shown
    /// peek; a stale open or a cancelled poll stops; a refusal stops and keeps what is shown; any other failure keeps
    /// what is shown and is tried again.
    private func followed(_ summary: RoomPreviewSummary, sequence: UInt64, after token: String, _ result: Result<RoomPeek, NetworkFailure>)
        -> FollowStep
    {
        guard sequence == newest, case .showing(let preview) = storedState, case .peeked(let shown) = preview.content else {
            return .stop
        }
        switch result {
        case .success(let next):
            retryToken = nil
            if !next.events.isEmpty || preview.followFailed {
                let peek = RoomPeek(events: shown.events + next.events, state: shown.state, end: next.end ?? shown.end)
                setState(.showing(UnjoinedRoomPreview(summary: summary, content: .peeked(peek), summaryFailure: preview.summaryFailure)))
            }
            return FollowStep(after: token, next)
        case .failure(.cancelled):
            return .stop
        case .failure(let error):
            retryToken = token
            if !preview.followFailed {
                setState(.showing(UnjoinedRoomPreview(summary: summary, content: .peeked(shown), summaryFailure: preview.summaryFailure, followFailed: true)))
            }
            if case .rejected = error { return .stop }
            return .retry
        }
    }

    /// The pauses after one, two, three and more failed polls in a row; the last one repeats.
    static let retryDelays: [Duration] = [.seconds(2), .seconds(5), .seconds(15), .seconds(30), .seconds(60)]

    /// Moves the count of following tasks by `step`, telling the observers of `runningTasks`.
    private func countFollowers(by step: Int) {
        registrar.withMutation(of: self, keyPath: \.runningTasks) {
            followers &+= step
        }
    }

    /// Counts an answer for an older open.
    private func discard() {
        registrar.withMutation(of: self, keyPath: \.discardedResults) {
            storedDiscarded += 1
        }
    }

    /// Replaces the state.
    private func setState(_ state: RoomPreviewState) {
        registrar.withMutation(of: self, keyPath: \.state) {
            storedState = state
        }
    }
}

/// What the following of a peeked room does after one poll.
private enum FollowStep {
    /// Poll again from this token.
    case continueFrom(String)
    /// Poll again from the same token after a pause.
    case retry
    /// Stop following.
    case stop

    /// The step after a poll from `token` answered `next`: its `end` is the next token; an answer without one that
    /// carried no events is read from the same token again (`peeking_events.yaml`: `start` "is usually the same token
    /// supplied to `from=`"), and one without a token after events leaves nothing to go on from without repeating them.
    init(after token: String, _ next: RoomPeek) {
        switch next.end {
        case let end?: self = .continueFrom(end)
        case nil: self = next.events.isEmpty ? .continueFrom(token) : .stop
        }
    }
}

/// Where the preview pane's data comes from: the directory reader, or a double.
nonisolated package protocol RoomPreviewing: Sendable {
    /// What `target` looks like to someone who has not joined it.
    func summary(of target: RoomOrAlias, via: [ServerName]) async throws(NetworkFailure) -> RoomPreviewSummary
    /// The recent events and state of a world-readable room.
    func peek(_ room: RoomId) async throws(NetworkFailure) -> RoomPeek
    /// The events of a world-readable room that arrived after `token` (a peek's or an earlier answer's `end`), waiting
    /// on the server when none has yet (`GET /events?room_id=`).
    func peekNext(_ room: RoomId, from token: String) async throws(NetworkFailure) -> RoomPeek
}

/// The directory reader as the preview pane's source.
nonisolated package struct DirectoryReaderPreviews: RoomPreviewing {
    /// How long the server may hold one `GET /events` poll open when nothing has arrived: a long poll near the 35 s
    /// `timeout` of `peeking_events.yaml`'s example, so an idle room costs one request every half minute.
    package static let followWait = Duration.seconds(30)

    /// The reader.
    private let reader: DirectoryReader

    /// A source over `reader`.
    package init(reader: DirectoryReader) {
        self.reader = reader
    }

    /// The reader's summary, built from the room's state when the server refuses to read it without a token (a
    /// guest's, ES 1.4.7).
    package func summary(of target: RoomOrAlias, via: [ServerName]) async throws(NetworkFailure) -> RoomPreviewSummary {
        try await reader.previewSummary(of: target, via: via)
    }

    /// The reader's peek.
    package func peek(_ room: RoomId) async throws(NetworkFailure) -> RoomPeek {
        try await reader.peek(room)
    }

    /// The reader's `/events` poll, held open for `followWait` at most.
    package func peekNext(_ room: RoomId, from token: String) async throws(NetworkFailure) -> RoomPeek {
        try await reader.peekNext(room, after: token, wait: Self.followWait)
    }
}

/// What the preview pane shows.
package enum RoomPreviewState {
    /// Nothing is open.
    case idle
    /// The summary of this target is on its way.
    case loading(RoomOrAlias)
    /// A room's preview.
    case showing(UnjoinedRoomPreview)
    /// The summary could not be had.
    case failed(RoomOrAlias, RoomPreviewFailure)
}

/// One room's preview: its summary, what is known of its content, and what the user can do about joining it.
package struct UnjoinedRoomPreview {
    /// The summary.
    package let summary: RoomPreviewSummary
    /// The content below the summary.
    package let content: RoomPreviewContent
    /// A failed summary read while the directory’s room information remains visible.
    package let summaryFailure: RoomPreviewFailure?
    /// Whether the latest attempt to follow the message history failed.
    package let followFailed: Bool

    /// A preview from its parts.
    package init(summary: RoomPreviewSummary, content: RoomPreviewContent, summaryFailure: RoomPreviewFailure? = nil, followFailed: Bool = false) {
        self.summary = summary
        self.content = content
        self.summaryFailure = summaryFailure
        self.followFailed = followFailed
    }

    /// What the user can do to get into the room, from its join rule and the user's own membership.
    package var action: RoomPreviewAction {
        RoomPreviewAction(summary)
    }
}

/// What a preview shows of a room's content.
package enum RoomPreviewContent {
    /// The room is not world-readable, so there is nothing to show before joining.
    case notPeekable
    /// The room is world-readable and its events are on their way.
    case peeking
    /// The events and state the peek read.
    case peeked(RoomPeek)
    /// The peek failed; the summary stays.
    case peekFailed(RoomPreviewFailure)
}

/// What the user can do to get into a previewed room.
package enum RoomPreviewAction: Sendable, Equatable {
    /// Join it at once.
    case join
    /// Join it through the room's restriction: the server lets the user in when they are in one of the allowed
    /// rooms, which only the server can tell.
    case joinRestricted(allowedRooms: [RoomId])
    /// Join it through the room's restriction or ask to join (`knock_restricted`): a member of one of the allowed rooms
    /// joins, anyone else may knock (`_index.md` "Join rules"); the allowed rooms are kept so the bar can tell which.
    case joinRestrictedOrKnock(allowedRooms: [RoomId])
    /// Ask to join (`knock`).
    case knock
    /// Accept the invitation the user holds.
    case acceptInvite
    /// The room is by invitation only and the user holds none.
    case needsInvitation
    /// The user is in the room already.
    case alreadyJoined
    /// The user is banned from the room.
    case banned

    /// The action the summary allows. An absent join rule means a public room, as the specification says.
    init(_ summary: RoomPreviewSummary) {
        switch summary.membership {
        case .joined?: self = .alreadyJoined
        case .banned?: self = .banned
        case .invited?: self = .acceptInvite
        case .knocked?, .left?, nil: self = Self.byRule(summary)
        }
    }

    /// The action for a user who holds no membership that decides it: the join rule's, as `DirectoryJoinAction`
    /// gives it to the directory too.
    private static func byRule(_ summary: RoomPreviewSummary) -> RoomPreviewAction {
        RoomPreviewAction(DirectoryJoinAction(joinRule: summary.joinRule, allowedRooms: summary.allowedRooms))
    }

    /// The preview's action for the join rule's `action`.
    package init(_ action: DirectoryJoinAction) {
        switch action {
        case .join: self = .join
        case .joinRestricted(let allowed): self = .joinRestricted(allowedRooms: allowed)
        case .joinRestrictedOrKnock(let allowed): self = .joinRestrictedOrKnock(allowedRooms: allowed)
        case .knock: self = .knock
        case .needsInvitation: self = .needsInvitation
        }
    }
}

/// Why a summary or a peek could not be had, in the terms the pane explains.
package enum RoomPreviewFailure: Sendable, Equatable {
    /// The room or alias does not exist, or the server cannot see it.
    case notFound
    /// The server refused to show the user this room.
    case notAllowed
    /// The server could not be reached or did not answer well; trying again may help.
    case unavailable
    /// Another refusal of the server.
    case refused

    /// The failure a request's failure means.
    init(_ failure: NetworkFailure) {
        switch failure {
        case .rejected(.notFound, _), .rejected(.unrecognized, _): self = .notFound
        case .rejected(.forbidden, _), .rejected(.unauthorized, _): self = .notAllowed
        case .rejected: self = .refused
        case .connectivity, .outcomeUnknown, .rateLimited, .serverUnavailable, .authentication, .interactiveAuthRequired, .protocolViolation, .cancelled,
            .localFault:
            self = .unavailable
        }
    }
}
