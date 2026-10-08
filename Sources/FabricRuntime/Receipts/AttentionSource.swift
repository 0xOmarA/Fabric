package import FabricCore
package import FabricStore
package import FabricSync
package import FabricWork
internal import Synchronization

/// The process's attention facts (backbone 2.3, PN 1.11.3): FabricUI's `AttentionPublisher` writes raw facts with
/// instants into this mutex-guarded source at most once per frame, and the runtime carries them into every
/// `CommitContext` (read at `BEGIN`, `lastInput` refreshed from the system-wide `InputIdleSource`) and into the
/// receipt gate. The agent's source stays `.none`: it has no attention source (C5).
///
/// Recency is never published: consumers judge the facts against their own clock reading, so a fact that stopped
/// changing can never become a stale conclusion (attack R1-B2). Every instant this source stamps is the process's
/// injected continuous clock (`TimeSource.continuousNow`), the clock of receipts and of the facts' own instants
/// (backbone 3.7, CR-W6-4).
///
/// ```swift
/// let attention = AttentionSource(idle: SystemInputIdle(), time: .system)
/// attention.publish(facts)                                  // FabricUI, per frame
/// let parts = SyncEngineParts(..., contexts: attention.syncContexts, ...)
/// ```
package final class AttentionSource: Sendable {
    /// The facts as last published.
    private let facts = Mutex(AttentionFacts.none)
    /// System-wide input idle time.
    private let idle: any InputIdleSource
    /// Publications after the first, for the receipt gate's driver.
    private let changes = WakeSignal()
    /// The process's clocks: the `now` of every work context.
    private let time: TimeSource

    /// A source with no facts, refreshing input recency from `idle` and reading `now` from `time`.
    package init(idle: any InputIdleSource, time: TimeSource) {
        self.idle = idle
        self.time = time
    }

    /// Records newly published facts.
    package func publish(_ value: AttentionFacts) {
        facts.withLock { $0 = value }
        changes.notify()
    }

    /// The system-wide input idle time the facts are refreshed from.
    package var idleSource: any InputIdleSource {
        idle
    }

    /// The facts as published.
    package var published: AttentionFacts {
        facts.withLock { $0 }
    }

    /// The facts at `now` with `lastInput` refreshed from the system-wide idle time (PN 1.3.6).
    package func refreshed(at now: ContinuousClock.Instant) -> AttentionFacts {
        published.refreshingLastInput(idle: idle.idleNow(), at: now)
    }

    /// The commit context of a transaction beginning now, on the injected continuous clock, that applies a response
    /// received at `receivedAt`.
    package func context(receivedAt: ContinuousClock.Instant) -> CommitContext {
        let now = time.continuousNow
        return CommitContext(attention: refreshed(at: now), now: now, receivedAt: receivedAt)
    }

    /// The sync engine's commit contexts over this source: the engine reads `now` from its own injected clock.
    package var syncContexts: CommitContextSource {
        CommitContextSource { [self] now in refreshed(at: now) }
    }

    /// The intent engine's, the importer's and the job drain's commit contexts over this source.
    package var workContexts: WriteContextSource {
        WriteContextSource { [self] in
            context(receivedAt: time.continuousNow)
        }
    }
}
