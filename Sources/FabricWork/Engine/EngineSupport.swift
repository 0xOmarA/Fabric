package import FabricCore
package import FabricStore

/// Why an owner-side work loop (importer, engine, job drain) stopped; `AccountRuntime` maps it to its
/// `LoopExit` (backbone 6.4).
package enum WorkStop: Error, Sendable, Equatable {
    /// This process no longer owns the store; the next owner resumes from the committed state.
    case ownershipLost
}

/// The `CommitContext` of the work loops' transactions, supplied by the runtime (attention facts in the app,
/// `.none` in the agent, backbone 2.3).
package struct WriteContextSource: Sendable {
    /// Where the contexts come from.
    private let origin: WriteContextOrigin

    /// A source over the runtime's provider.
    package init(_ make: @escaping @Sendable () -> CommitContext) {
        origin = .provided(make)
    }

    /// No attention facts, both instants read at BEGIN from the continuous clock of the component that writes, so a
    /// test's manual clock stamps its transactions (backbone 3.7: no real time outside the clock).
    package static let withoutAttention = WriteContextSource(origin: .attentionless)

    /// A source of `origin`.
    private init(origin: WriteContextOrigin) {
        self.origin = origin
    }

    /// The context of the next transaction of a component whose clocks are `time`.
    func context(on time: TimeSource) -> CommitContext {
        switch origin {
        case .provided(let make):
            return make()
        case .attentionless:
            let instant = time.continuousNow
            return CommitContext(attention: .none, now: instant, receivedAt: instant)
        }
    }
}

/// Where a `WriteContextSource` takes its contexts from.
private enum WriteContextOrigin: Sendable {
    /// The runtime's provider.
    case provided(@Sendable () -> CommitContext)
    /// No attention facts, instants from the writing component's continuous clock.
    case attentionless
}

/// FabricWork's name for FabricCore's `JitterSource`, which moved to FabricCore/Time (backbone 3.7, CR-W13-19) so every
/// module draws backoff jitter from one injectable source; C-DONE removes it.
package typealias JitterSource = FabricCore.JitterSource
