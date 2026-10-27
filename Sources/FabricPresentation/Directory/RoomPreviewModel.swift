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
/// below the summary. Everything is held in memory: nothing is written to the account store, so a preview never
/// touches the room's membership epochs.
///
/// ```swift
/// let preview = RoomPreviewModel(source: DirectoryReaderPreviews(reader: reader))
/// preview.open(.alias(alias), via: [])
/// ```
package final class RoomPreviewModel: Observable {
    /// Where summaries and peeks come from.
    private let source: any RoomPreviewing
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The tasks of the opens.
    private let tasks = ModelTasks()
    /// The sequence of the newest open.
    private var newest: UInt64 = 0
    /// What the pane shows.
    private var storedState = RoomPreviewState.idle
    /// Answers that arrived for an older open and were not shown.
    private var storedDiscarded = 0

    /// A model reading through `source`.
    package init(source: any RoomPreviewing) {
        self.source = source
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

    /// The number of tasks still running (tests and diagnostics).
    package var runningTasks: Int {
        tasks.count
    }

    /// Opens `target`; `via` names servers to ask when the user's homeserver knows nothing of the room.
    package func open(_ target: RoomOrAlias, via: [ServerName]) {
        newest &+= 1
        let sequence = newest
        setState(.loading(target))
        let source = source
        tasks.spawn { [weak self] in
            let result: Result<RoomPreviewSummary, NetworkFailure>
            do throws(NetworkFailure) {
                result = .success(try await source.summary(of: target, via: via))
            } catch {
                result = .failure(error)
            }
            self?.summarised(target, sequence: sequence, result)
        }
    }

    /// Closes whatever is shown and makes every answer still on its way stale.
    package func close() {
        newest &+= 1
        setState(.idle)
    }

    /// Takes a summary's end: shown only when it belongs to the newest open; a world-readable room is peeked next.
    private func summarised(_ target: RoomOrAlias, sequence: UInt64, _ result: Result<RoomPreviewSummary, NetworkFailure>) {
        guard sequence == newest else {
            discard()
            return
        }
        switch result {
        case .failure(let failure):
            setState(.failed(target, RoomPreviewFailure(failure)))
        case .success(let summary):
            guard summary.worldReadable else {
                setState(.showing(UnjoinedRoomPreview(summary: summary, content: .notPeekable)))
                return
            }
            setState(.showing(UnjoinedRoomPreview(summary: summary, content: .peeking)))
            let source = source
            let room = summary.id
            tasks.spawn { [weak self] in
                let peek: Result<RoomPeek, NetworkFailure>
                do throws(NetworkFailure) {
                    peek = .success(try await source.peek(room))
                } catch {
                    peek = .failure(error)
                }
                self?.peeked(summary, sequence: sequence, peek)
            }
        }
    }

    /// Takes a peek's end: shown only when it belongs to the newest open.
    private func peeked(_ summary: RoomPreviewSummary, sequence: UInt64, _ result: Result<RoomPeek, NetworkFailure>) {
        guard sequence == newest else {
            discard()
            return
        }
        switch result {
        case .success(let peek): setState(.showing(UnjoinedRoomPreview(summary: summary, content: .peeked(peek))))
        case .failure(let failure): setState(.showing(UnjoinedRoomPreview(summary: summary, content: .peekFailed(RoomPreviewFailure(failure)))))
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

/// Where the preview pane's data comes from: the directory reader, or a double.
nonisolated package protocol RoomPreviewing: Sendable {
    /// What `target` looks like to someone who has not joined it.
    func summary(of target: RoomOrAlias, via: [ServerName]) async throws(NetworkFailure) -> RoomPreviewSummary
    /// The recent events and state of a world-readable room.
    func peek(_ room: RoomId) async throws(NetworkFailure) -> RoomPeek
}

/// The directory reader as the preview pane's source.
nonisolated package struct DirectoryReaderPreviews: RoomPreviewing {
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

    /// A preview from its parts.
    package init(summary: RoomPreviewSummary, content: RoomPreviewContent) {
        self.summary = summary
        self.content = content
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

    /// The action for a user who holds no membership that decides it.
    private static func byRule(_ summary: RoomPreviewSummary) -> RoomPreviewAction {
        switch summary.joinRule {
        case nil, .public?: .join
        case .knock?, .knockRestricted?: .knock
        case .restricted?: .joinRestricted(allowedRooms: summary.allowedRooms)
        case .invite?, .private?, .unknown?: .needsInvitation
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
