package import FabricAPI
package import FabricCore

/// What one process's coordinator is built from; the composition root of each role fills it in.
package struct CoordinatorConfiguration: Sendable {
    /// Where the accounts' homeservers are.
    package let accounts: any AccountEndpoints
    /// Tokens and rejected-token reports (EI's `CredentialStore`).
    package let credentials: any CredentialSource
    /// The wire.
    package let transport: any HTTPTransport
    /// The clocks; deadlines, pauses, breakers and debounces use the continuous one.
    package let time: TimeSource
    /// The process's clocks, whose continuous reading stamps `Received.receivedAt` (backbone 3.7, CR-W6-4): the clock
    /// every `CommitContext` of the process reads, so observation windows and times since receipt follow it. The
    /// same clocks as `time` in the app; a test host or an accelerated agent runs them apart from the real time its
    /// requests' deadlines need.
    package let receipts: TimeSource
    /// Where large `/sync` bodies spill.
    package let spill: SpillLocation
    /// The jitter of coordinator retries (backbone 4.6): random in production, fixed in tests so a retry's delay is exact.
    package let jitter: JitterSource
    /// Whether requests carry the transport's real-time backstop behind the coordinator's deadlines (ES 1.3.3).
    package let backstops: CoordinatorBackstops
    /// The composition's census (backbone 6.4, CR-W13-70): the coordinator counts its exchanges in flight
    /// (`net.inFlight`), shareable reads (`net.singleFlight`), negative-cache entries (`net.negativeCache`), requests
    /// waiting at admission (`net.admissionWaiters`), deadline watches (`net.deadlineWatches`) and its clock's sleepers.
    package let census: ResourceCensus

    /// A configuration whose receipts are stamped on the clocks of its deadlines, with the production retry jitter and
    /// the backstops `time` calls for.
    package init(
        accounts: any AccountEndpoints, credentials: any CredentialSource, transport: any HTTPTransport,
        time: TimeSource, spill: SpillLocation, census: ResourceCensus = .standalone()
    ) {
        self.init(
            accounts: accounts, credentials: credentials, transport: transport, time: time, receipts: time, spill: spill, census: census)
    }

    /// A configuration whose deadlines run on `time` and whose receipts are stamped on the process's `receipts`, with the
    /// production retry jitter (`JitterSource.random`) and the backstops `time` calls for
    /// (`CoordinatorBackstops.following(_:)`): what every composition root over the system clocks wants.
    package init(
        accounts: any AccountEndpoints, credentials: any CredentialSource, transport: any HTTPTransport,
        time: TimeSource, receipts: TimeSource, spill: SpillLocation, census: ResourceCensus = .standalone()
    ) {
        self.init(
            accounts: accounts, credentials: credentials, transport: transport, time: time, receipts: receipts,
            jitter: .random, backstops: .following(time), spill: spill, census: census)
    }

    /// A configuration with every part stated: a test fixes `jitter` so a retry waits an exact delay.
    package init(
        accounts: any AccountEndpoints, credentials: any CredentialSource, transport: any HTTPTransport,
        time: TimeSource, receipts: TimeSource, jitter: JitterSource, backstops: CoordinatorBackstops, spill: SpillLocation,
        census: ResourceCensus = .standalone()
    ) {
        self.accounts = accounts
        self.credentials = credentials
        self.transport = transport
        self.time = time
        self.receipts = receipts
        self.jitter = jitter
        self.backstops = backstops
        self.spill = spill
        self.census = census
    }
}

/// Whether the coordinator's requests carry the transport's real-time backstop (ES 1.3.3, `TransportBackstop`).
package enum CoordinatorBackstops: Sendable, Equatable {
    /// Every request carries a `timeoutInterval` well behind its first-byte and idle deadlines: the system clocks.
    case systemTimeouts
    /// No request carries one: a manual clock, whose deadlines move only when a test advances it.
    case disabled

    /// The backstops of a coordinator on `time`: disabled when its activity is tracked, which only a manual test clock
    /// sets up (backbone 3.7), so a request held by a test is ended by the coordinator's own deadline and never by real
    /// time behind it; the system timeouts otherwise.
    package static func following(_ time: TimeSource) -> CoordinatorBackstops {
        switch time.activity {
        case .untracked: .systemTimeouts
        case .tracked: .disabled
        }
    }
}

/// Where an account's requests go: the registry knows each account's homeserver (declared here so FabricNet
/// needs nothing above FabricAPI; the runtime implements it over the registry).
package protocol AccountEndpoints: Sendable {
    /// The homeserver of `account`.
    func homeserver(of account: AccountKey) async -> HomeserverLookup
}

/// The answer of `AccountEndpoints`.
package enum HomeserverLookup: Sendable, Equatable {
    /// The account's homeserver.
    case found(HomeserverURL)
    /// No such account is registered (removed or never created): its requests fail as not signed in.
    case notRegistered
    /// The registry cannot be read now (a moment's storage trouble, the table moved by a migration): nothing is known
    /// about the account, so its requests wait and look again, and never fail as not signed in, which would end its
    /// session over a read that failed.
    case unreadable
}

/// Where `/sync` bodies above the spill threshold go (backbone 2.1, DC 6.3 step 3).
package enum SpillLocation: Sendable, Equatable {
    /// Every body stays in memory (tests, and processes without an account root).
    case memoryOnly
    /// The `/sync` bodies of each account larger than `above` spill to `staging/spill/sync.json` under these paths.
    /// Every composition root spills above `SpillThreshold.standard`; a test lowers the threshold so that a body of a
    /// few kilobytes takes the spill path (CR-W13-111).
    case accounts(FabricPaths, above: SpillThreshold = .standard)
}
