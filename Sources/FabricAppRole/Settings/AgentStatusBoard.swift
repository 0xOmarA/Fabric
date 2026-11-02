package import FabricRuntime
internal import Synchronization

/// The agent registration as the app last saw it (PN 1.2.3, 1.10.1): the notification pane's background-item line,
/// the effective notification state it shows and the quit sheet's concerns read it here. The composition feeds it the
/// registrar's published states while the runtime runs; a process that skips registration (the in-process suites and
/// the suite bundles, which never register an agent) says so instead of guessing an agent's state.
///
/// ```swift
/// let board = AgentStatusBoard(.reconciling)
/// board.record(.running(instance))
/// board.reading     // .state(.running(instance))
/// ```
nonisolated package final class AgentStatusBoard: Sendable {
    /// The reading.
    private let current: Mutex<AgentStatusReading>
    /// The subscribers of later changes, by number.
    private let subscribers = Mutex<AgentSubscribers>(AgentSubscribers())

    /// A board starting at `reading`.
    package init(_ reading: AgentStatusReading) {
        current = Mutex(reading)
    }

    /// Every later change of the reading; the stream ends when the subscriber stops iterating.
    package func changes() -> AsyncStream<AgentStatusReading> {
        let (stream, continuation) = AsyncStream.makeStream(of: AgentStatusReading.self, bufferingPolicy: .bufferingNewest(1))
        let number = subscribers.withLock { subscribers in
            subscribers.last &+= 1
            subscribers.continuations[subscribers.last] = continuation
            return subscribers.last
        }
        continuation.onTermination = { [weak self] _ in
            _ = self?.subscribers.withLock { $0.continuations.removeValue(forKey: number) }
        }
        return stream
    }

    /// The registration as last seen.
    package var reading: AgentStatusReading {
        current.withLock { $0 }
    }

    /// The registrar published `state`.
    package func record(_ state: RegistrationState) {
        current.withLock { $0 = .state(state) }
        for continuation in subscribers.withLock({ Array($0.continuations.values) }) {
            continuation.yield(.state(state))
        }
    }

    /// The line and the availability of the agent for a process whose preference is `preference`.
    package func agent(preference: BackgroundDeliveryPreference) -> AgentFacts {
        switch reading {
        case .skipped:
            AgentFacts(registering: false, availability: .available)
        case .reconciling:
            AgentFacts(registering: true, availability: .unavailable(.agentNotRunning(.noLiveAgent)))
        case .state(let state):
            switch state {
            case .registering, .verifying: AgentFacts(registering: preference == .on, availability: state.availability)
            // A serving agent (agent access 2.3) reads as `notWanted` does: it delivers no notifications.
            case .notWanted, .serving, .running, .needsApproval, .notRunning: AgentFacts(registering: false, availability: state.availability)
            }
        }
    }
}

/// The subscribers of a board's changes.
nonisolated private struct AgentSubscribers: Sendable {
    /// The number of the last subscriber.
    var last: UInt64 = 0
    /// Their continuations.
    var continuations: [UInt64: AsyncStream<AgentStatusReading>.Continuation] = [:]
}

/// What the app knows about the agent registration.
nonisolated package enum AgentStatusReading: Sendable, Equatable {
    /// This process never registers an agent (registration skipped): nothing is reported about one.
    case skipped
    /// The registrar has not published a state yet.
    case reconciling
    /// The registrar's latest state.
    case state(RegistrationState)
}

/// The agent's part of the notification facts.
nonisolated package struct AgentFacts: Sendable, Equatable {
    /// Whether the registrar is starting or verifying the item.
    package let registering: Bool
    /// Whether the agent can deliver while the app is closed.
    package let availability: AgentAvailability
}
