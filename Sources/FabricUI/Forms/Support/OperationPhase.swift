/// Where one user-started operation stands (ES 1.8.11, EI E7): it ends in `succeeded` or `failed`, both typed,
/// and a form that shows `running` always has a task or a deadline that will end it.
///
/// ```swift
/// switch phase {
/// case .idle: showButton()
/// case .running: showProgress()
/// case .succeeded(let value): showResult(value)
/// case .failed(let failure): showFailure(failure)
/// }
/// ```
nonisolated package enum OperationPhase<Success: Sendable & Equatable, Failure: Sendable & Equatable>: Sendable, Equatable {
    /// Nothing was started.
    case idle
    /// Started and not ended.
    case running
    /// Ended well, with this result.
    case succeeded(Success)
    /// Ended badly, for this typed reason.
    case failed(Failure)

    /// Whether the operation ended, one way or the other.
    package var isTerminal: Bool {
        switch self {
        case .succeeded, .failed: true
        case .idle, .running: false
        }
    }
}
