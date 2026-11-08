import FabricAgentAccess
import FabricCore
import FabricRuntime
import FabricStore
import FabricWork
import Synchronization

/// Process signals as `DistributedProcessSignals` delivers them (backbone 2.5): a post reaches only the `incoming()`
/// streams already registered when it is posted, so a signal posted before a reader registers is lost to it.
final class RegisteredOnlySignals: ProcessSignals {
    /// The streams registered so far.
    private let streams = Mutex<[TrackedStream<ProcessSignal>.Continuation]>([])

    /// Signals with no stream registered.
    init() {}

    /// Delivers `signal` to every stream registered now.
    func post(_ signal: ProcessSignal) {
        for stream in streams.withLock({ $0 }) {
            stream.yield(signal)
        }
    }

    /// A stream of the signals posted from now on.
    func incoming() -> TrackedStream<ProcessSignal> {
        let pair = TrackedStream<ProcessSignal>.makeStream(bufferingPolicy: .unbounded)
        streams.withLock { $0.append(pair.continuation) }
        return pair.stream
    }
}

/// The grant anchor with a hook on its first read: the hook runs after the item was read and before the contents are
/// returned, so what it changes is what another process changes while agent access is reading its grants.
actor FirstReadHookAnchor: GrantAnchorReading {
    /// The anchor read.
    private let base: any GrantAnchorReading
    /// The hook, until the first read takes it.
    private var hook: (@Sendable () async -> Void)?

    /// `base`, with `hook` run inside its first read.
    init(base: any GrantAnchorReading, hook: @escaping @Sendable () async -> Void) {
        self.base = base
        self.hook = hook
    }

    /// The base's contents; the first read runs the hook after reading them.
    func contents() async throws(GrantAnchorFailure) -> GrantAnchorContents {
        let contents = try await base.contents()
        if let hook {
            self.hook = nil
            await hook()
        }
        return contents
    }
}

extension AgentAccessParts {
    /// These parts with the given ones in place of their own.
    func replacing(
        catalog: [AccessCatalogEntry]? = nil, grantAnchor: (any GrantAnchorReading)? = nil, signals: (any ProcessSignals)? = nil,
        kinds: RegisteredKinds? = nil
    ) -> AgentAccessParts {
        AgentAccessParts(
            catalog: catalog ?? self.catalog, listener: listener, accounts: accounts, accessRegistry: accessRegistry, devicePreferences: devicePreferences,
            agentStore: agentStore, grantAnchor: grantAnchor ?? self.grantAnchor, notices: notices, demand: demand, signals: signals ?? self.signals,
            clock: clock, activity: activity, build: build, kinds: kinds ?? self.kinds, rates: rates, listPageSize: listPageSize)
    }
}
