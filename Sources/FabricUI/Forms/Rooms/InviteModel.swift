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
    /// The identity server holds an invitation for the email address and the room shows it as pending; whoever signs
    /// up with the address joins as invited.
    case invitedByEmail
    /// The email address was not invited, for this reason.
    case notInvitedByEmail(EmailInviteRefusal)
}

/// Why an email address was not invited (DESIGN 3.17.4's reasons).
nonisolated package enum EmailInviteRefusal: Sendable, Equatable {
    /// The account uses no identity server, or none Fabric can use.
    case identityServerOff
    /// The identity server's terms were not accepted.
    case termsNotAccepted
    /// The homeserver refused the invitation by address.
    case refusedByServer
    /// It could not be recorded or sent.
    case failed
}

/// Who an invitation names: a Matrix user, or an email address the identity server looks up and, when nobody uses it,
/// holds the invitation for (DESIGN 3.17.4).
nonisolated package enum Invitee: Sendable, Hashable {
    /// A Matrix user.
    case user(UserId)
    /// An email address, as typed.
    case email(String)

    /// The user, when the invitee is one.
    package var user: UserId? {
        if case .user(let user) = self { user } else { nil }
    }

    /// The text that names the invitee.
    package var text: String {
        switch self {
        case .user(let user): user.rawValue
        case .email(let address): address
        }
    }
}

/// Invites email addresses to a room through the account's identity server (DESIGN 3.17.4; `AddressInvitations`).
nonisolated package protocol AddressInviting: Sendable {
    /// Invites the person behind `address` to `room`: the Matrix user it is bound to, or the address itself.
    func invite(email address: String, to room: RoomId) async -> InviteOutcome
}

/// Invites people to a room: the app role submits `MembershipCommand` (DC 12.1).
nonisolated package protocol RoomInviting: Sendable {
    /// Invites `user` to `room`.
    func invite(_ user: UserId, to room: RoomId) async -> InviteOutcome
}

/// What happened to one person on the list.
nonisolated package struct InviteResult: Sendable, Equatable {
    /// The person or address.
    package let invitee: Invitee
    /// How it ended; `nil` for a person whose invitation did not finish in time.
    package let outcome: InviteOutcome?

    /// The result of `invitee`.
    package init(invitee: Invitee, outcome: InviteOutcome?) {
        self.invitee = invitee
        self.outcome = outcome
    }

    /// The result of the user `user`.
    package init(user: UserId, outcome: InviteOutcome?) {
        self.init(invitee: .user(user), outcome: outcome)
    }

    /// The user invited, nil for an email address.
    package var user: UserId? {
        invitee.user
    }
}

/// What is wrong with the list.
nonisolated package enum InviteProblem: Sendable, Equatable {
    /// Nobody was named.
    case nobody
    /// This entry is not a Matrix ID.
    case invalid(String)
    /// The room's rules no longer let the account invite anyone (C-87).
    case notAllowed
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
    /// Invites email addresses, when the account can (an identity server chosen and its terms accepted); nil when an
    /// email address is not an entry the form takes. The composition sets it once it read the account's identity
    /// server, which may be after the form opened.
    package var addresses: (any AddressInviting)?
    /// Bounds each invitation.
    private let runner: AttemptRunner<InviteOutcome>
    /// The people still to invite.
    private var queue: [Invitee] = []
    /// The results so far.
    private var results: [InviteResult] = []
    /// The person being invited while the rest of the pending rows wait.
    package private(set) var activeInvitee: Invitee?
    /// The original submitted order stays stable while results arrive or a particular person is retried.
    package private(set) var invitees: [Invitee] = []
    /// Whether the room's rules let the account invite now, as the composition reads them while the form shows (C-87):
    /// while false the form says so and Add invites no one; true again, the form is as it was.
    package var mayInvite = true {
        didSet {
            if mayInvite != oldValue {
                permissionChanged()
            }
        }
    }
    /// What the composition keeps alive with the form to follow the room's rules.
    package var follows: AnyObject?

    /// A form inviting to `room` through `inviter`, suggesting people found by `people`, hinting as `hints` say; email
    /// addresses go through `addresses` when the account can invite by email.
    package init(
        room: RoomId, inviter: any RoomInviting, people: any PeopleFinding, hints: InviteHints = .none, addresses: (any AddressInviting)? = nil,
        time: TimeSource
    ) {
        self.room = room
        self.hints = hints
        self.inviter = inviter
        self.addresses = addresses
        suggestions = PeopleSuggestionsModel(finder: people, time: time)
        runner = AttemptRunner(time: time)
        super.init(.editing([]))
        settles(on: runner)
        settles(on: suggestions)
    }

    /// The room's rules changed while the form is edited: it says so, or stops saying so, keeping its other problems.
    private func permissionChanged() {
        guard case .editing(let problems) = state else {
            return
        }
        let others = problems.filter { $0 != .notAllowed }
        move(to: .editing(mayInvite ? others : [.notAllowed] + others))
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

    /// The people named in `text`, its entries as `PeopleEntries` splits them, or what is wrong with it.
    package static func people(in text: String) -> Result<[UserId], InviteFailure> {
        invitees(in: text, emails: false).map { $0.compactMap(\.user) }
    }

    /// The invitees named in `text`, email addresses among them when `emails`, or what is wrong with it.
    package static func invitees(in text: String, emails: Bool) -> Result<[Invitee], InviteFailure> {
        let entries = PeopleEntries.split(text)
        guard !entries.isEmpty else {
            return .failure(InviteFailure(problems: [.nobody]))
        }
        var invitees: [Invitee] = []
        var problems: [InviteProblem] = []
        for entry in entries {
            let invitee: Invitee
            if let user = try? UserId(entry) {
                invitee = .user(user)
            } else if emails, let address = try? ThreePidAddress(email: entry) {
                invitee = .email(address.address)
            } else {
                problems.append(.invalid(entry))
                continue
            }
            if !invitees.contains(invitee) {
                invitees.append(invitee)
            }
        }
        return problems.isEmpty ? .success(invitees) : .failure(InviteFailure(problems: problems))
    }

    /// Invites the people named in `text`.
    package func invite(_ text: String) {
        guard case .editing = state, mayInvite else {
            return
        }
        switch Self.invitees(in: text, emails: addresses != nil) {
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

    /// Retries a particular failed invitation, or all failures for a bulk caller, preserving the original row order.
    /// A request that timed out may still arrive and is never sent a second time.
    package func retryFailed(_ invitee: Invitee? = nil) {
        guard case .finished(let finished) = state else { return }
        let failed = finished.filter { result in
            guard invitee == nil || result.invitee == invitee else { return false }
            switch result.outcome {
            case .failed?, .notInvitedByEmail?: return true
            case .invited?, .alreadyMember?, .invitedByEmail?, nil: return false
            }
        }
        guard !failed.isEmpty else { return }
        results = finished.filter { !failed.contains($0) }
        queue = failed.map(\.invitee)
        next()
    }

    /// Goes back to the form, abandoning the invitation in progress.
    package func reset() {
        runner.cancel()
        queue = []
        results = []
        invitees = []
        activeInvitee = nil
        move(to: .editing([]))
    }

    /// Invites the next person, or finishes.
    private func next() {
        let ordered = invitees.compactMap { invitee in results.first { $0.invitee == invitee } }
        guard !queue.isEmpty else {
            activeInvitee = nil
            move(to: .finished(ordered))
            return
        }
        let invitee = queue.removeFirst()
        activeInvitee = invitee
        move(to: .inviting(done: ordered, remaining: queue.count + 1))
        let inviter = inviter
        let addresses = addresses
        let room = room
        let operation: @Sendable () async -> InviteOutcome = {
            switch invitee {
            case .user(let user): await inviter.invite(user, to: room)
            case .email(let address): await addresses?.invite(email: address, to: room) ?? .notInvitedByEmail(.identityServerOff)
            }
        }
        runner.start(limit: Self.limit, operation: operation) { [weak self] end in
            let outcome: InviteOutcome? =
                switch end {
                case .finished(let outcome): outcome
                case .timedOut: nil
                }
            self?.results.append(InviteResult(invitee: invitee, outcome: outcome))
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
