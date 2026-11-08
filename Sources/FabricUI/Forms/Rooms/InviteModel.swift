internal import FabricAPI
package import FabricCore
package import FabricPresentation
internal import Foundation

/// How inviting one person ended.
nonisolated package enum InviteOutcome: Sendable, Equatable {
    /// The invitation is sent, or queued with the room's other work.
    case invited
    /// The person is already in the room or already invited.
    case alreadyMember
    /// It was not sent.
    case failed(RoomAdminFailure)
}

/// Invites people to a room: the app role submits `MembershipCommand` (DC 12.1).
nonisolated package protocol RoomInviting: Sendable {
    /// Invites `user` to `room`.
    func invite(_ user: UserId, to room: RoomId) async -> InviteOutcome
}

/// What happened to one person on the list.
nonisolated package struct InviteResult: Sendable, Equatable {
    /// The person.
    package let user: UserId
    /// How it ended; `nil` for a person whose invitation did not finish in time.
    package let outcome: InviteOutcome?
}

/// What is wrong with the list.
nonisolated package enum InviteProblem: Sendable, Equatable {
    /// Nobody was named.
    case nobody
    /// This entry is not a Matrix ID.
    case invalid(String)
}

/// Where the invite form stands.
nonisolated package enum InviteState: Sendable, Equatable {
    /// The form is shown, with what is wrong with the last list.
    case editing([InviteProblem])
    /// The people are being invited one after another.
    case inviting(done: [InviteResult], remaining: Int)
    /// Every person has a result.
    case finished([InviteResult])
}

/// The model of the invite form (ES 1.8.1): suggests people for the entry being typed through DC 14.6's people search
/// (`users.yaml`: the invite sheet merges the server's directory with local members), parses the list, invites each
/// person in turn and ends with one typed result per person, so one refusal never hides the others.
///
/// ```swift
/// model.suggestions.search(InviteModel.lastEntry(in: text))
/// model.invite("@bob:example.org, @cy:example.org")
/// ```
package final class InviteModel: StateModel<InviteState> {
    /// How long one invitation may take before it is reported as unfinished.
    package static let limit = Duration.seconds(30)

    /// The room invited to.
    package let room: RoomId
    /// The people suggested for the entry being typed.
    package let suggestions: PeopleSuggestionsModel
    /// Which people get the hint that a guest's invitation may not reach them (ES 1.4.7).
    package let hints: InviteHints
    /// Sends the invitations.
    private let inviter: any RoomInviting
    /// Bounds each invitation.
    private let runner: AttemptRunner<InviteOutcome>
    /// The people still to invite.
    private var queue: [UserId] = []
    /// The results so far.
    private var results: [InviteResult] = []
    /// The people of the running or last invitation in the order their results come: those with a result first, then
    /// the queue, so a view names the people still waiting as `invitees.dropFirst(done.count)`.
    package private(set) var invitees: [UserId] = []

    /// A form inviting to `room` through `inviter`, suggesting people found by `people`, hinting as `hints` say.
    package init(
        room: RoomId, inviter: any RoomInviting, people: any PeopleFinding, hints: InviteHints = .none, time: TimeSource
    ) {
        self.room = room
        self.hints = hints
        self.inviter = inviter
        suggestions = PeopleSuggestionsModel(finder: people, time: time)
        runner = AttemptRunner(time: time)
        super.init(.editing([]))
        settles(on: runner)
        settles(on: suggestions)
    }

    /// The number of tasks still running (tests and diagnostics).
    package var runningTasks: Int {
        runner.runningTasks + suggestions.runningTasks
    }

    /// The entry being typed: the text after the last comma or white space, which the suggestions search for.
    package static func lastEntry(in text: String) -> String {
        guard let separator = text.lastIndex(where: Self.isSeparator) else {
            return text
        }
        return String(text[text.index(after: separator)...])
    }

    /// `text` with the entry being typed replaced by `user`, followed by a separator for the next entry.
    package static func completing(_ text: String, with user: UserId) -> String {
        let kept = text.lastIndex(where: Self.isSeparator).map { String(text[...$0]) } ?? ""
        return kept + user.rawValue + ", "
    }

    /// Whether `character` separates entries of the list.
    private static func isSeparator(_ character: Character) -> Bool {
        character == "," || character.isWhitespace
    }

    /// The people named in `text`, separated by commas or white space, or what is wrong with it.
    package static func people(in text: String) -> Result<[UserId], InviteFailure> {
        let entries = text.split(whereSeparator: isSeparator).map(String.init)
        guard !entries.isEmpty else {
            return .failure(InviteFailure(problems: [.nobody]))
        }
        var people: [UserId] = []
        var problems: [InviteProblem] = []
        for entry in entries {
            if let user = try? UserId(entry), !people.contains(user) {
                people.append(user)
            } else if (try? UserId(entry)) == nil {
                problems.append(.invalid(entry))
            }
        }
        return problems.isEmpty ? .success(people) : .failure(InviteFailure(problems: problems))
    }

    /// Invites the people named in `text`.
    package func invite(_ text: String) {
        guard case .editing = state else {
            return
        }
        switch Self.people(in: text) {
        case .failure(let failure):
            move(to: .editing(failure.problems))
        case .success(let people):
            suggestions.clear()
            queue = people
            invitees = people
            results = []
            next()
        }
    }

    /// Invites again the people whose invitation failed or did not finish, keeping everyone else's result: the finished
    /// list then holds every person of the invitation, the kept results first.
    package func retryFailed() {
        guard case .finished(let finished) = state else {
            return
        }
        let kept = finished.filter { result in
            switch result.outcome {
            case .invited?, .alreadyMember?: true
            case .failed?, nil: false
            }
        }
        let failed = finished.filter { !kept.contains($0) }.map(\.user)
        guard !failed.isEmpty else {
            return
        }
        results = kept
        queue = failed
        invitees = kept.map(\.user) + failed
        next()
    }

    /// Goes back to the form, abandoning the invitation in progress.
    package func reset() {
        runner.cancel()
        queue = []
        results = []
        invitees = []
        move(to: .editing([]))
    }

    /// Invites the next person, or finishes.
    private func next() {
        guard !queue.isEmpty else {
            move(to: .finished(results))
            return
        }
        let user = queue.removeFirst()
        move(to: .inviting(done: results, remaining: queue.count + 1))
        let inviter = inviter
        let room = room
        runner.start(limit: Self.limit, operation: { await inviter.invite(user, to: room) }) { [weak self] end in
            let outcome: InviteOutcome? =
                switch end {
                case .finished(let outcome): outcome
                case .timedOut: nil
                }
            self?.results.append(InviteResult(user: user, outcome: outcome))
            self?.next()
        }
    }
}

/// Everything wrong with a list.
nonisolated package struct InviteFailure: Error, Sendable, Equatable {
    /// The problems, in the order of the entries.
    package let problems: [InviteProblem]
}

/// Which people the invite sheet hints about (ES 1.4.7): a guest's server may skip the federation invite of its state
/// write (tuwunel, EI T6), so a guest inviting someone of another server is told that the invitation may not reach
/// them. It is a hint, not an error: Invite stays enabled and nothing else changes.
nonisolated package enum InviteHints: Sendable, Equatable {
    /// No hints: a full account's invitations reach every server.
    case none
    /// A guest of this server: people of other servers get the hint.
    case guestOf(ServerName)

    /// The hints for an account of `capabilities` on `server`.
    package init(capabilities: AccountCapabilities, server: ServerName) {
        switch capabilities.tokenAccess {
        case .member: self = .none
        case .guest: self = .guestOf(server)
        }
    }

    /// The hint under `user`.
    package func hint(for user: UserId) -> InviteHint {
        switch self {
        case .guestOf(let server) where user.server != server: .mayNotReach
        case .none, .guestOf: .none
        }
    }
}

/// The hint under one person of the invite sheet.
nonisolated package enum InviteHint: Sendable, Equatable {
    /// Nothing.
    case none
    /// "Invitations from a guest account may not reach people on other servers. A full account can invite them reliably."
    case mayNotReach
}
