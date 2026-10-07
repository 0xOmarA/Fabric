package import FabricCore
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

/// How a report ended.
nonisolated package enum ReportOutcome: Sendable, Equatable {
    /// The server took the report.
    case sent
    /// It did not.
    case failed(RoomAdminFailure)
}

/// Sends reports (`POST .../report`): the app role submits the request through the coordinator.
nonisolated package protocol Reporting: Sendable {
    /// Reports `target` with the user's `reason`.
    func report(_ target: ReportTarget, reason: String) async -> ReportOutcome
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
    /// The report is on its way.
    case sending
    /// The server took it.
    case sent
    /// No answer in time; the report may still arrive.
    case timedOut
}

/// The model of the report form (ES 1.8.1): checks the reason, sends the report and ends in `sent`, a typed failure or
/// `timedOut`. The reason is optional, as in the specification.
///
/// ```swift
/// let model = ReportModel(target: .event(room, event), reporter: reporter)
/// model.send(reason: "Spam")
/// ```
package final class ReportModel: StateModel<ReportState> {
    /// The longest reason the form takes, in characters.
    package static let reasonLimit = 2000
    /// How long sending may take before the form says so.
    package static let limit = Duration.seconds(30)

    /// What is reported.
    package let target: ReportTarget
    /// Sends the report.
    private let reporter: any Reporting
    /// Bounds sending.
    private let runner: AttemptRunner<ReportOutcome>

    /// A form reporting `target` through `reporter`.
    package init(target: ReportTarget, reporter: any Reporting, clock: any Clock<Duration> = ContinuousClock()) {
        self.target = target
        self.reporter = reporter
        runner = AttemptRunner(clock: clock)
        super.init(.editing(nil, nil))
    }

    /// The number of tasks still running (tests and diagnostics).
    package var runningTasks: Int {
        runner.runningTasks
    }

    /// How many late results were thrown away as stale (tests and diagnostics).
    package var discardedResults: Int {
        runner.discarded
    }

    /// Sends the report with `reason`.
    package func send(reason: String) {
        guard case .editing = state else {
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
        runner.start(limit: Self.limit, operation: { await reporter.report(target, reason: trimmed) }) { [weak self] end in
            switch end {
            case .finished(.sent): self?.move(to: .sent)
            case .finished(.failed(let failure)): self?.move(to: .editing(nil, failure))
            case .timedOut: self?.move(to: .timedOut)
            }
        }
    }

    /// Goes back to the form after a timeout, or leaves a form that is sending.
    package func reset() {
        runner.cancel()
        move(to: .editing(nil, nil))
    }
}
