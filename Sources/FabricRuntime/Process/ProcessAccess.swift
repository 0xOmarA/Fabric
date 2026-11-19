package import FabricAccount
package import FabricAPI
package import FabricCore
package import FabricSearch
internal import FabricNet
package import FabricStore
internal import os

/// Each account's readers, inbox, request sender, change source, ownership and facts as one serving process reaches
/// them across its episodes (agent access 2.6, CR-W12-53; PN 1.8.7). The agent role and the agent host build one per
/// process and switch it to each new episode's runtime, because the notification response router and agent access are
/// installed once per process while every episode has its own `ProcessRuntime` and so its own `ProcessAccounts`,
/// coordinator and network.
///
/// It forwards to the newest episode. Before the first episode, and while no episode runs, readers and inboxes come
/// from the accounts of a runtime that is built but never run, which open them on demand, so a response or a command
/// received by an idle process still reaches the account's inbox (the inbox never refuses a writer, backbone 3.8). A
/// request sender has no such stand-in: a never-run runtime's coordinator has no lease's tokens to refresh, so
/// `requestSender(for:)` waits until an episode is switched in (in `serving(.onDemand)` the episode a call's demand
/// starts, agent access 2.4), and the caller bounds the wait by its own deadline. Every episode has its own credential
/// store, the one its coordinator reads tokens from, so `requestSender(for:)` makes the account's credentials readable
/// in that episode's store before it hands the sender out (agent access 6.2).
///
/// | Part | While an episode runs | While idle |
/// |------|-----------------------|------------|
/// | readers, inbox | the episode's `ProcessAccounts` | the never-run runtime's |
/// | request sender | the episode's | waits for an episode |
/// | credentials for reads | attached in the episode's own credential store, never refreshed by a non-owner | none: the sender waits |
/// | ownership | the episode's coordinator | `notOwned` |
/// | change source | from the store version the current source's readers showed when `changes(of:)` handed it out, an `AccountFeedRelay` over the episode's coordinator, restarted at each switch from the version it reached | the same over the never-run coordinator, which owns nothing, so the relay watches commits across processes |
/// | facts | `ServerFactsRecord` from the account's store and `AccountCapabilities` with its registry row's access | the same |
///
/// ```swift
/// let access = ProcessAccess(initial: spare)
/// let router = NotificationResponseRouter(routing: .headless(relay), resolver: StoreDestinationResolver(readers: access), submitters: access)
/// await access.switchTo(ProcessAccess.Episode(runtime: runtime))
/// let sender = await access.requestSender(for: key)        // waits for an episode when none runs
/// let changes = await access.changes(of: key)              // run `changes.run()` in a child task, read `changes.feed`
/// ```
package actor ProcessAccess: ResponseSubmitters, AccountReaders {
    /// What one episode lends the process.
    package struct Episode: Sendable {
        /// The episode's accounts: the owner's readers and inbox when it owns, pools and inbox writers otherwise.
        package let accounts: ProcessAccounts
        /// The episode's request sender.
        package let sender: any RequestSender
        /// The episode's ownership coordinator.
        package let coordinator: OwnershipCoordinator
        /// The credential store the episode's request sender reads tokens from.
        package let credentials: CredentialStore

        /// The parts `runtime` lends.
        package init(runtime: ProcessRuntime) {
            accounts = runtime.accounts
            sender = runtime.environment.network.sender
            coordinator = runtime.coordinator
            credentials = runtime.environment.credentials
        }
    }

    /// Where the parts come from now.
    private enum Source {
        /// No episode runs: the never-run runtime's parts.
        case idle(Episode)
        /// An episode runs.
        case running(Episode)
    }

    /// The idle stand-in kept for when an episode ends.
    private let idle: Episode
    /// The current source.
    private var source: Source
    /// Woken at every switch, for senders and change sources waited on.
    private let switched = WakeSignal()
    /// The process's environment parts every episode shares: the registry, signals, Keychain custody and clocks.
    private let environment: RuntimeEnvironment
    /// The accounts this process let go of (`forget(_:)`): logged out or removed, so nothing is opened on them again.
    private var forgotten: Set<AccountKey> = []

    /// Access starting idle over `initial`, a runtime that is built but never run.
    package init(initial: ProcessRuntime) {
        idle = Episode(runtime: initial)
        source = .idle(idle)
        environment = initial.environment
    }

    /// Makes `episode` (a new episode's) the one the parts come from.
    package func switchTo(_ episode: Episode) {
        source = .running(episode)
        switched.notify()
    }

    /// The episode ended: the parts come from the idle stand-in again and senders wait for the next episode.
    package func episodeEnded() {
        source = .idle(idle)
        switched.notify()
    }

    /// `account`'s submitter through the current source; none for an account this process forgot.
    package func submitter(for account: AccountKey) async -> SubmitterLookup {
        guard !forgotten.contains(account) else {
            return .unavailable
        }
        return await current.accounts.submitter(for: account)
    }

    /// `account`'s readers through the current source; none for an account this process forgot.
    package func readers(for account: AccountKey) async -> ReaderLookup {
        guard !forgotten.contains(account) else {
            return .unavailable
        }
        return await current.accounts.readers(for: account)
    }

    /// Lets go of everything this process opened on `account`, which is being logged out or was removed (EI 1.11): the
    /// reader pools and inbox writers of the idle stand-in and of the running episode, and every change source's relay
    /// round over it, which ends here and starts no other. Nothing is opened on it again, so once the logout journal
    /// wipes the account's folder no descriptor of this process keeps the deleted store, its log or its inbox readable
    /// and their blocks allocated. A wipe does not wait for other processes' readers (only the owner lock is taken), so
    /// letting go is each process's own part; the running episode forgets its own when it yields the logging-out account
    /// (`ProcessRuntime`), and agent access calls this when it hears the registry change. The account is forgotten for
    /// the life of the process: a key never comes back once its account logs out (`loggingOut` only moves forward, and a
    /// sign-in, the same account's again included, registers a new random key, `AccountCreation`).
    package func forget(_ account: AccountKey) async {
        forgotten.insert(account)
        await idle.accounts.forget(account)
        if case .running(let episode) = source {
            await episode.accounts.forget(account)
        }
        switched.notify()
    }

    /// Makes `account`'s sealing key available to this process when the Keychain and the store's binding allow it
    /// (EI 1.7's custody check), whoever owns the account: agent access MACs requests and controls and verifies grants
    /// with it even while another process owns every account (agent access 4.3).
    package func ensureSealingKey(of account: AccountKey) async {
        await current.accounts.ensureSealingKey(of: account)
    }

    /// The running episode's request sender for the authenticated idempotent reads any process may make (agent access
    /// 6.2, BB 3.4: people search, the public room directory, profiles, alias resolution, room summaries), with
    /// `account`'s credentials made readable in that episode's credential store first, whoever owns the account: only
    /// an owner's runtime attaches them, so without this a non-owner's read waits for a token until its deadline. The
    /// sealing key is made available first; an attachment the episode's owner made is kept, with its refresher, and a
    /// non-owner's never refreshes: a token the server rejects waits for the owner's refresh. Waits until an episode
    /// runs, or `.cancelled` when the calling task is cancelled first (a call's deadline, which answers the retryable
    /// `waiting_for_owner`).
    package func requestSender(for account: AccountKey) async -> SenderLookup {
        guard let episode = await runningEpisode() else {
            return .cancelled
        }
        await episode.accounts.ensureSealingKey(of: account)
        if case .readers(let readers) = await episode.accounts.readers(for: account) {
            await episode.credentials.attachForReads(account, readers: readers, route: .nonOwner(PassiveRefreshRequests()))
        }
        return .sender(episode.sender)
    }

    /// Whether a read of `account` that has not answered yet waits for an owner (agent access 2.4, 6.2): no episode runs,
    /// so its sender has not started yet, or the running episode's credential store holds a token the server rejected
    /// whose refresh by the owner has not been read yet. A directory read whose deadline passes while this holds
    /// answers the retryable `waiting_for_owner`, not `server_unreachable`.
    package func awaitsOwner(of account: AccountKey) async -> Bool {
        guard case .running(let episode) = source else {
            return true
        }
        return await episode.credentials.awaitsOwnerRefresh(of: account)
    }

    /// Whether this process owns `account` now: the running episode's coordinator owns it. An idle process owns nothing.
    package func ownership(of account: AccountKey) async -> AccountOwnershipNow {
        guard case .running(let episode) = source, case .owning = await episode.coordinator.state(of: account) else {
            return .notOwned
        }
        return .owned
    }

    /// `account`'s facts: the server facts its store recorded and its capabilities under its registry row's access (the
    /// profile-field policy among them); `unavailable` when the account is not registered or its store cannot be read.
    package func facts(of account: AccountKey) async -> AccountFactsLookup {
        let row: RegisteredAccount
        do throws(RegistryFailure) {
            guard let found = try await environment.registry.accounts().first(where: { $0.key == account }) else {
                return .unavailable
            }
            row = found
        } catch {
            Log.agentAccess.error("the registry could not be read for an account's facts: \(cases: error)")
            return .unavailable
        }
        guard case .readers(let readers) = await readers(for: account) else {
            return .unavailable
        }
        let stored: StoredServerFacts
        do {
            stored = try await readers.read { snapshot throws(StoreFailure) in try ServerFactsRecord.read(in: snapshot) }.value
        } catch {
            Log.agentAccess.error("an account's server facts could not be read: \(cases: error)")
            return .unavailable
        }
        let capabilities = AccountCapabilities(access: row.access, versions: stored.values.versions, policy: AccountManagementPolicy(stored))
        return .facts(AccountFacts(server: stored, capabilities: capabilities))
    }

    /// A change source of `account`: a feed kept moving, whoever owns the account, while its `run()` runs, that carries
    /// every commit made after this call returns. Its starting position is read here, not when `run()` first runs: a
    /// caller starts `run()` in a task the scheduler may run after the owner's next commit, and a position read then
    /// would already include that commit, so the feed would never carry it. When the store cannot be read now the
    /// position is `unread`, and the first relay that reads the store publishes one coarse record.
    package func changes(of account: AccountKey) async -> AccountChangeSource {
        let start: FeedPosition
        switch await readers(for: account) {
        case .readers(let readers): start = await FeedPosition.current(of: readers)
        case .unavailable: start = .unread
        }
        return AccountChangeSource(account: account, access: self, time: environment.time, start: start)
    }

    /// The process's clocks and tracked activity, on which directory reads time their deadlines (agent access 6.2).
    package nonisolated var time: TimeSource {
        environment.time
    }

    /// The message search of `account` (agent access 15.17) through the process's one seam (`RuntimeEnvironment.search`,
    /// `docs/research/search-spec-proposal.md#the-search-engine-contract`), built for each call over `readers`; damage a query meets reaches the
    /// account's owner through the current episode's coordinator (`AccountSearchDamage`), the idle stand-in's while no
    /// episode runs, which owns nothing, so the damage is logged and the owner finds it at its own next query.
    package func messageSearch(of account: AccountKey, user: UserId, readers: ReaderPool) -> any AccountMessageSearch {
        environment.search.account(AccountSearchParts(account: account, user: user, readers: readers, damage: searchDamage(of: account)))
    }

    /// Where damage a search read of `account` meets is reported (DC 14.8): the account's owner, through the current
    /// episode's coordinator.
    package func searchDamage(of account: AccountKey) -> any SearchDamageSink {
        switch source {
        case .idle(let episode), .running(let episode): AccountSearchDamage(account: account, coordinator: episode.coordinator)
        }
    }

    /// The server search of `account` (DC 14.9) while this process owns it: the runtime's lease-scoped source, whose
    /// pages store and index their hits in the commit that stores them; `nil` while another process owns it or no
    /// episode runs, since only the owner writes the account's store.
    package func ownedServerSearch(of account: AccountKey) async -> (any ServerSearchSource)? {
        guard case .running(let episode) = source, let runtime = await episode.coordinator.runtime(of: account) else {
            return nil
        }
        let sender = episode.sender
        let time = environment.time
        guard case .current(let search) = runtime.leaseScoped(AccountServerSearch.self, build: { runtime.serverSearch(sender: sender, time: time) }) else {
            return nil
        }
        return search
    }

    /// Every account's homeserver clock as this process's account contexts estimate it (agent access 12.1).
    package nonisolated var serverClocks: HomeserverClockBook {
        environment.serverClocks
    }

    /// `account`'s homeserver time now (backbone 3.7; agent access 4.7, 11, 12.1; CR-W12-114), for the parts of a
    /// process that are no account's owner: the process's estimate, which the account's context feeds from every
    /// response while this process owns the account. While no response this process saw carried the homeserver's
    /// `Date`, as for an agent that only observes an account the app owns, the `Date` of one unauthenticated
    /// `GET /_matrix/client/versions` to the account's homeserver, through the running episode's sender, feeds it; an
    /// answer without a readable `Date` makes the Mac's clock stand in, and asks that get no answer back off
    /// (`HomeserverClockBook`). Unknown while the account is not registered, no episode runs or that request fails
    /// (offline it fails at once), until the stand-in.
    package func serverTime(of account: AccountKey) async -> Knowledge<ServerInstant> {
        let sender: (any RequestSender)? =
            switch source {
            case .running(let episode): episode.sender
            case .idle: nil
            }
        let registry = environment.registry
        return await environment.serverClocks.now(on: account, time: environment.time) { @Sendable () async -> ServerTimeAnswer in
            guard let sender else {
                return .noAnswer
            }
            let homeserver: HomeserverURL
            do throws(RegistryFailure) {
                guard let row = try await registry.accounts().first(where: { $0.key == account }) else {
                    return .noAnswer
                }
                homeserver = row.homeserver
            } catch {
                Log.agentAccess.error("the registry could not be read for an account's homeserver clock: \(cases: error)")
                return .noAnswer
            }
            let options = ReadOptions(base: SendOptions(whenOffline: .failImmediately, trace: TraceID.random()))
            do throws(NetworkFailure) {
                switch try await sender.read(GetVersions(), scope: .anonymous(homeserver), options: options).serverDate {
                case .known(let date): return .dated(date)
                case .confirmedAbsent, .unknown, .unavailable: return .undated
                }
            } catch {
                Log.agentAccess.error("the homeserver's clock could not be read: \(cases: error)")
                return Self.timeAnswer(after: error)
            }
        }
    }

    /// What a failed request for the homeserver's time tells: an HTTP answer of the server (a refusal, a 5xx, a rate
    /// limit, a challenge, an undecodable body) is an answer without a readable `Date`; anything else is no answer.
    package nonisolated static func timeAnswer(after failure: NetworkFailure) -> ServerTimeAnswer {
        switch failure {
        case .rejected, .serverUnavailable, .rateLimited, .interactiveAuthRequired, .protocolViolation: .undated
        case .connectivity, .outcomeUnknown, .authentication, .cancelled, .localFault: .noAnswer
        }
    }

    /// `account`'s sealing key as this process's custodian knows it (agent access 4.3, 4.8): what agent access derives
    /// its MAC, token and step keys from, read the way the account's store reads do, never with a Keychain dialog.
    package nonisolated func sealing(for account: AccountKey) -> any SealingKeyProvider {
        environment.custodian.sealingKey(for: account)
    }

    /// The registry every episode shares (agent access 4.3: who each granted account is).
    package nonisolated var registry: AccountRegistry {
        environment.registry
    }

    /// The connection profile of this process's role, for the stores agent access opens itself (an inbox read).
    package nonisolated var connectionProfile: ConnectionProfile {
        environment.role.connectionProfile
    }

    /// The data root (agent access 7.7: the folder files are never read from, and each account's staging folder).
    package nonisolated var paths: FabricPaths {
        environment.paths
    }

    /// Whether an episode runs now (the host's `servingPlan` probe and tests).
    package var episodeRunning: Bool {
        switch source {
        case .idle: false
        case .running: true
        }
    }

    /// One round of `account`'s change source: a relay over the current source's coordinator into `feed`, from
    /// `position`, with the switch generation it belongs to; `unavailable` when the store cannot be read now. An `unread`
    /// position stays `unread`, so the relay's first read of the store publishes one coarse record that covers every
    /// commit since the source was handed out.
    func relayRound(of account: AccountKey, into feed: ChangeFeed, from position: FeedPosition) async -> RelayRound {
        let generation = switched.generation
        let episode = current
        guard !forgotten.contains(account) else {
            return .forgotten
        }
        guard case .readers(let readers) = await episode.accounts.readers(for: account) else {
            return .unavailable(generation)
        }
        let relay = AccountFeedRelay(
            account: account, ownership: episode.coordinator, readers: readers, feed: feed, signals: environment.signals,
            sealing: environment.custodian.sealingKey(for: account), time: environment.time, position: position)
        return .relay(relay, generation)
    }

    /// The running episode, waiting until one runs; `nil` when the calling task is cancelled first.
    private func runningEpisode() async -> Episode? {
        while !Task.isCancelled {
            let generation = switched.generation
            if case .running(let episode) = source {
                return episode
            }
            await switched.wait(since: generation)
        }
        return nil
    }

    /// Returns at the first switch after `generation`, or when the calling task is cancelled.
    func waitForSwitch(since generation: Int) async {
        await switched.wait(since: generation)
    }

    /// The parts of the current source.
    private var current: Episode {
        switch source {
        case .idle(let episode): episode
        case .running(let episode): episode
        }
    }
}

/// One account's change source (agent access 2.6): `feed` carries a record for every commit of the account's store made
/// after `ProcessAccess.changes(of:)` handed the source out, precise while this process owns it and coarse otherwise
/// (`AccountFeedRelay`), across episode switches and however late `run()` first runs. `CommitWait` waits on it.
///
/// ```swift
/// let changes = await access.changes(of: key)
/// group.addTask { await changes.run() }
/// let found = await CommitWait.until(feed: changes.feed) { await read() }
/// ```
package struct AccountChangeSource: Sendable {
    /// The account.
    package let account: AccountKey
    /// The feed tools subscribe to.
    package let feed = ChangeFeed()
    /// The process's access.
    let access: ProcessAccess
    /// The clocks and activity the relay's children run in.
    let time: TimeSource
    /// The store version the readers showed when `changes(of:)` handed the source out, where the first relay starts.
    let start: FeedPosition

    /// Keeps `feed` moving until the calling task is cancelled or the process forgets the account (it is being logged out
    /// or was removed, `ProcessAccess.forget(_:)`, and nothing of it changes here again): from `start`, a relay over the
    /// current episode's coordinator until the next switch, then a new one from the store version the last reached, so
    /// neither a commit made before `run()` first runs nor one made during a switch is lost.
    package func run() async {
        var position = start
        while !Task.isCancelled {
            switch await access.relayRound(of: account, into: feed, from: position) {
            case .forgotten:
                return
            case .relay(let relay, let generation):
                await withTrackedTaskGroup(in: time.activity, of: Void.self) { group in
                    group.addTask("access.changes.relay") { await relay.run() }
                    group.addTask("access.changes.switch") { await access.waitForSwitch(since: generation) }
                    await group.next()
                    group.cancelAll()
                }
                position = await relay.position
            case .unavailable(let generation):
                await access.waitForSwitch(since: generation)
            }
        }
    }
}

/// One round of a change source.
enum RelayRound: Sendable {
    /// A relay for the source of this switch generation.
    case relay(AccountFeedRelay, Int)
    /// The store cannot be read now; wait for the switch after this generation.
    case unavailable(Int)
    /// The process forgot the account: the source ends.
    case forgotten
}

/// Whether this process owns an account now.
package enum AccountOwnershipNow: Sendable, Equatable {
    /// Its running episode owns it.
    case owned
    /// Another process owns it, nobody does, or no episode runs here.
    case notOwned
}

/// An account's facts, or why they cannot be read.
package enum AccountFactsLookup: Sendable, Equatable {
    /// The facts.
    case facts(AccountFacts)
    /// The account is not registered, or its store cannot be read now.
    case unavailable
}

/// What agent access reads of an account's server (agent access 2.6): the recorded server facts and the capabilities
/// they and the account's access give, the profile-field policy among them.
package struct AccountFacts: Sendable, Equatable {
    /// The server facts the store recorded.
    package let server: StoredServerFacts
    /// The account's capabilities.
    package let capabilities: AccountCapabilities
}

/// A request sender as `ProcessAccess.requestSender(for:)` found it.
package enum SenderLookup: Sendable {
    /// The running episode's sender.
    case sender(any RequestSender)
    /// The wait was cancelled before an episode ran.
    case cancelled
}
