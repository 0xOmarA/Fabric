internal import FabricAPI
package import FabricCore
package import FabricPresentation
internal import Foundation

/// What is reported to the server's administrators.
nonisolated package enum ReportTarget: Sendable, Equatable {
    /// One event of a room.
    case event(RoomId, EventId)
    /// A whole room.
    case room(RoomId)
    /// A user.
    case user(UserId)
}

/// A report recorded on this Mac, which the app sends to the server once it can, even after a relaunch.
nonisolated package struct ReportTicket: Sendable, Hashable {
    /// The 16 bytes of the report's command, as its receipt names it.
    package let bytes: [UInt8]

    /// The ticket of the report recorded as the command of `bytes`.
    package init(bytes: [UInt8]) {
        self.bytes = bytes
    }
}

/// How recording a report ended.
nonisolated package enum ReportSubmission: Sendable, Equatable {
    /// It is recorded, and goes to the server once it can.
    case recorded(ReportTicket)
    /// It could not be recorded: nothing will be sent.
    case failed(RoomAdminFailure)
}

/// How a report ended.
nonisolated package enum ReportOutcome: Sendable, Equatable {
    /// The server took the report.
    case sent
    /// It did not.
    case failed(RoomAdminFailure)
    /// It was taken back before it left this Mac.
    case withdrawn
}

/// What taking back a report that has not been answered did.
nonisolated package enum ReportWithdrawal: Sendable, Equatable {
    /// Nothing of it had left this Mac, and it never will: the report is not sent.
    case withdrawn
    /// Its request had already left, or the server already took it: it cannot be taken back.
    case alreadyLeft
    /// Fabric could not take it back (the store could not be written, or another process owns the account); it may
    /// still be sent.
    case failed
}

/// Sends reports (`POST .../report`): the app role records the request as a command, follows it until the server
/// answered, and takes it back while nothing of it has left this Mac.
nonisolated package protocol Reporting: Sendable {
    /// Records the report of `target` with the user's `reason`; it goes to the server once it can.
    func submit(_ target: ReportTarget, reason: String) async -> ReportSubmission
    /// How the report `ticket` names ended, once the server answered; returns `.failed(.connection(.cancelled))` when the
    /// calling task is cancelled first, and the report is still sent.
    func end(of ticket: ReportTicket) async -> ReportOutcome
    /// Takes back the report `ticket` names while nothing of it has left this Mac.
    func withdraw(_ ticket: ReportTicket) async -> ReportWithdrawal
}

extension Reporting {
    /// Records the report of `target` with `reason` and answers once the server did.
    package func report(_ target: ReportTarget, reason: String) async -> ReportOutcome {
        switch await submit(target, reason: reason) {
        case .recorded(let ticket): await end(of: ticket)
        case .failed(let failure): .failed(failure)
        }
    }
}

/// What is wrong with the report form.
nonisolated package enum ReportProblem: Sendable, Equatable {
    /// The reason is longer than the form takes.
    case reasonTooLong(limit: Int)
}

/// Where the report form stands.
nonisolated package enum ReportState: Sendable, Equatable {
    /// The form is shown, with what is wrong with the last submission.
    case editing(ReportProblem?, RoomAdminFailure?)
    /// The report is on its way; nothing offered claims to stop it.
    case sending
    /// The server took it.
    case sent
    /// The server has not answered in time: the report is still on its way, and Don't Send can take it back while
    /// nothing of it has left this Mac. `withdrawFailed` says a Don't Send could not take it back.
    case waiting(withdrawFailed: Bool)
    /// Don't Send is taking it back.
    case withdrawing
    /// It was taken back before anything of it left this Mac: no report was sent.
    case withdrawn
    /// Don't Send came too late: the request had already left, so the report stands.
    case tooLate
}

/// The model of the report form (ES 1.8.1): checks the reason, records the report and follows it to `sent` or a typed
/// failure. One press of Send Report files one report: while it sends the form offers nothing that claims to stop it,
/// and once the server has not answered in time (`waiting`) the form says so and offers Don't Send, which takes the
/// report back only while nothing of it has left this Mac and says which happened. The reason is optional, as in the
/// specification.
///
/// ```swift
/// let model = ReportModel(target: .event(room, event), reporter: reporter, time: time)
/// model.send(reason: "Spam")
/// ```
package final class ReportModel: StateModel<ReportState> {
    /// The longest reason the form takes, in characters.
    package static let reasonLimit = 2000
    /// How long sending may take before the form says the server has not answered.
    package static let limit = Duration.seconds(30)

    /// What is reported.
    package let target: ReportTarget
    /// Sends the report.
    private let reporter: any Reporting
    /// Bounds recording the report.
    private let submissions: AttemptRunner<ReportSubmission>
    /// Bounds following it.
    private let follows: AttemptRunner<ReportOutcome>
    /// Bounds taking it back.
    private let withdrawals: AttemptRunner<ReportWithdrawal>
    /// The report recorded by this form, once it is.
    private var ticket: ReportTicket?

    /// A form reporting `target` through `reporter`.
    package init(target: ReportTarget, reporter: any Reporting, time: TimeSource) {
        self.target = target
        self.reporter = reporter
        submissions = AttemptRunner(time: time)
        follows = AttemptRunner(time: time)
        withdrawals = AttemptRunner(time: time)
        super.init(.editing(nil, nil))
        settles(on: submissions)
        settles(on: follows)
        settles(on: withdrawals)
    }

    /// The number of tasks still running (tests and diagnostics).
    package var runningTasks: Int {
        submissions.runningTasks + follows.runningTasks + withdrawals.runningTasks
    }

    /// How many late results were thrown away as stale (tests and diagnostics).
    package var discardedResults: Int {
        submissions.discarded + follows.discarded + withdrawals.discarded
    }

    /// The reasons a report of this target offers as choices: a message's (C-161: spam, harassment or hate, illegal or
    /// harmful content, something else); none for a room or a person, whose report is the person's words alone.
    package var reasonChoices: [String] {
        guard case .event = target else {
            return []
        }
        return [RoomCopy.reportReasonSpam, RoomCopy.reportReasonAbuse, RoomCopy.reportReasonHarmful, RoomCopy.reportReasonOther]
    }

    /// Sends the report with the reason chosen at `choice` (an index of `reasonChoices`) leading the person's words
    /// `reason`, or alone when they wrote none; without a choice, as `send(reason:)`.
    package func send(reason: String, choice: Int?) {
        guard let choice, reasonChoices.indices.contains(choice) else {
            send(reason: reason)
            return
        }
        let chosen = reasonChoices[choice]
        let words = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        send(reason: words.isEmpty ? chosen : "\(chosen): \(words)")
    }

    /// Sends the report with `reason`: once per press, and only from the form.
    package func send(reason: String) {
        guard case .editing = state, !submissionBlocked else {
            return
        }
        let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= Self.reasonLimit else {
            move(to: .editing(.reasonTooLong(limit: Self.reasonLimit), nil))
            return
        }
        move(to: .sending)
        let reporter = reporter
        let target = target
        submissions.start(limit: Self.limit, operation: { await reporter.submit(target, reason: trimmed) }) { [weak self] end in
            guard let self else {
                return
            }
            switch end {
            case .finished(.recorded(let ticket)):
                self.ticket = ticket
                follow(ticket)
            case .finished(.failed(let failure)): move(to: .editing(nil, failure))
            case .timedOut: move(to: .waiting(withdrawFailed: false))
            }
        }
    }

    /// Permission and a missing target cannot be corrected in the report form.
    var submissionBlocked: Bool {
        switch state {
        case .editing(_, .connection(.refused(.forbidden))?), .editing(_, .connection(.refused(.notFound))?): true
        default: false
        }
    }

    /// Follows the recorded report until the server answered, or says it has not in time.
    private func follow(_ ticket: ReportTicket) {
        let reporter = reporter
        follows.start(limit: Self.limit, operation: { await reporter.end(of: ticket) }) { [weak self] end in
            switch end {
            case .finished(.sent): self?.move(to: .sent)
            case .finished(.failed(let failure)): self?.move(to: .editing(nil, failure))
            case .finished(.withdrawn): self?.move(to: .withdrawn)
            case .timedOut: self?.move(to: .waiting(withdrawFailed: false))
            }
        }
    }

    /// Don't Send, offered once the server has not answered in time: takes the report back while nothing of it has left
    /// this Mac, and says so; otherwise says it is too late.
    package func dontSend() {
        guard case .waiting = state else {
            return
        }
        guard let ticket else {
            /* Recording itself has not answered: there is nothing yet to take back. */
            move(to: .waiting(withdrawFailed: true))
            return
        }
        move(to: .withdrawing)
        let reporter = reporter
        withdrawals.start(limit: Self.limit, operation: { await reporter.withdraw(ticket) }) { [weak self] end in
            switch end {
            case .finished(.withdrawn): self?.move(to: .withdrawn)
            case .finished(.alreadyLeft): self?.move(to: .tooLate)
            case .finished(.failed), .timedOut: self?.move(to: .waiting(withdrawFailed: true))
            }
        }
    }
}
