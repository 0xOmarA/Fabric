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

    /// A configuration whose receipts are stamped on the clocks of its deadlines.
    package init(
        accounts: any AccountEndpoints, credentials: any CredentialSource, transport: any HTTPTransport,
        time: TimeSource, spill: SpillLocation
    ) {
        self.init(accounts: accounts, credentials: credentials, transport: transport, time: time, receipts: time, spill: spill)
    }

    /// A configuration whose deadlines run on `time` and whose receipts are stamped on the process's `receipts`.
    package init(
        accounts: any AccountEndpoints, credentials: any CredentialSource, transport: any HTTPTransport,
        time: TimeSource, receipts: TimeSource, spill: SpillLocation
    ) {
        self.accounts = accounts
        self.credentials = credentials
        self.transport = transport
        self.time = time
        self.receipts = receipts
        self.spill = spill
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
}

/// Where response bodies above 4 MiB go (backbone 2.1, DC 6.3 step 3).
package enum SpillLocation: Sendable, Equatable {
    /// Every body stays in memory (tests, and processes without an account root).
    case memoryOnly
    /// The `/sync` bodies of each account spill to `staging/spill/sync.json` under these paths.
    case accounts(FabricPaths)

    /// The size above which a body spills.
    static let threshold = 4 * 1_024 * 1_024
}
