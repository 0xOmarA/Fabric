/// The name of a `StoreFailure` case without its payload, as `quarantine.failure` stores it (backbone 2.7, 3.2).
///
/// A quarantine row keeps only which kind of failure first quarantined the scope, for diagnostics and the
/// repair job; the payload (a row location, a constraint's text) is not needed to repair the room. Writing goes
/// through `StoreFailure.name` and `caseName`, reading through `init(caseName:)`, so the stored text has one
/// spelling. A row written by a newer build may name a case this build does not know: it decodes as
/// `unknown` with the text kept, never as an error, because the name never decides what the repair does.
package enum StoreFailureName: Sendable, Hashable {
    /// `StoreFailure.fenced`.
    case fenced
    /// `StoreFailure.positionMoved`.
    case positionMoved
    /// `StoreFailure.diskFull`.
    case diskFull
    /// `StoreFailure.io`.
    case io
    /// `StoreFailure.busy`.
    case busy
    /// `StoreFailure.corrupt`.
    case corrupt
    /// `StoreFailure.corruptRow`.
    case corruptRow
    /// `StoreFailure.corruptProjection`.
    case corruptProjection
    /// `StoreFailure.schemaTooNew`.
    case schemaTooNew
    /// `StoreFailure.sealingKeyUnavailable`.
    case sealingKeyUnavailable
    /// `StoreFailure.constraint`.
    case constraint
    /// `StoreFailure.projectionOrder`.
    case projectionOrder
    /// A name this build does not know, written by a newer build; the stored text is kept as it was.
    case unknown(UnknownFailureName)

    /// The name of `failure`'s case.
    package init(_ failure: StoreFailure) {
        self =
            switch failure {
            case .fenced: .fenced
            case .positionMoved: .positionMoved
            case .diskFull: .diskFull
            case .io: .io
            case .busy: .busy
            case .corrupt: .corrupt
            case .corruptRow: .corruptRow
            case .corruptProjection: .corruptProjection
            case .schemaTooNew: .schemaTooNew
            case .sealingKeyUnavailable: .sealingKeyUnavailable
            case .constraint: .constraint
            case .projectionOrder: .projectionOrder
            }
    }

    /// The name stored as `text`; text that names no case of this build is `unknown(text)`.
    package init(caseName text: String) {
        self =
            switch text {
            case "fenced": .fenced
            case "positionMoved": .positionMoved
            case "diskFull": .diskFull
            case "io": .io
            case "busy": .busy
            case "corrupt": .corrupt
            case "corruptRow": .corruptRow
            case "corruptProjection": .corruptProjection
            case "schemaTooNew": .schemaTooNew
            case "sealingKeyUnavailable": .sealingKeyUnavailable
            case "constraint": .constraint
            case "projectionOrder": .projectionOrder
            default: .unknown(UnknownFailureName(text))
            }
    }

    /// The stored text: the Swift case name, or the kept text of an `unknown` name.
    package var caseName: String {
        switch self {
        case .fenced: "fenced"
        case .positionMoved: "positionMoved"
        case .diskFull: "diskFull"
        case .io: "io"
        case .busy: "busy"
        case .corrupt: "corrupt"
        case .corruptRow: "corruptRow"
        case .corruptProjection: "corruptProjection"
        case .schemaTooNew: "schemaTooNew"
        case .sealingKeyUnavailable: "sealingKeyUnavailable"
        case .constraint: "constraint"
        case .projectionOrder: "projectionOrder"
        case .unknown(let name): name.text
        }
    }
}

/// Stored failure-name text that names no `StoreFailure` case of this build.
///
/// Only `StoreFailureName(caseName:)` creates one, after every known name failed to match, so an `unknown`
/// name can never spell a known case and two names that store the same text are always equal.
package struct UnknownFailureName: Sendable, Hashable {
    /// The stored text.
    package let text: String

    /// Wraps text already checked against every known name.
    fileprivate init(_ text: String) {
        self.text = text
    }
}

extension StoreFailure {
    /// The name of this failure's case, as a quarantine row records it.
    package var name: StoreFailureName { StoreFailureName(self) }
}
