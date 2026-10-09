package import FabricCore
package import FabricStore
package import FabricWork

/// The user-facing storage states of the window's failures (backbone 5.2): what a form says when a command could not
/// be recorded or a store read failed, without the details only a log needs.
nonisolated extension StoreUnavailability {
    /// The state of an inbox write that failed.
    package init(_ failure: CommandSubmitFailure) {
        switch failure {
        case .diskFull: self = .full
        case .sealingKeyUnavailable: self = .transient
        case .storage(let store): self.init(store)
        }
    }

    /// The state of a store operation that failed.
    package init(_ failure: StoreFailure) {
        switch failure {
        case .diskFull: self = .full
        case .io, .busy, .sealingKeyUnavailable: self = .transient
        case .corrupt, .schemaTooNew: self = .fatal
        case .fenced: self = .ownershipLost
        case .positionMoved, .corruptRow, .corruptProjection, .constraint, .projectionOrder: self = .localFault
        }
    }
}
