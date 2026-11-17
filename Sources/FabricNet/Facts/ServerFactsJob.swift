package import FabricAPI
package import FabricCore

/// Refreshes what Fabric knows about an account's homeserver: `/versions`, `/capabilities`, `/media/config`
/// (authenticated, v1.11) and `/auth_metadata` (ES 1.2.5; `capabilities.yaml`, `versions.yaml`,
/// `authed-content-repo.yaml` config).
///
/// The runtime's owner runs it from its supervised `ServerFactsLoop` (ES 1.2.5 as built, CR-W4-9) and records the
/// update in one fenced transaction of the `edge` module; this type does the four idempotent reads and the merge, so it
/// needs nothing above FabricAPI. The merge never overwrites a known value with a negative one: a failed or
/// refused fetch keeps what was known (STARTUP-10), and only a fact that was never known becomes
/// `confirmedAbsent` when the server says it does not serve the endpoint. Readers in any process read the
/// persisted row; nothing ever blocks on a refresh (C58, C81).
///
/// ```swift
/// let update = await ServerFactsJob(sender: coordinator).refresh(account: key, previous: stored, trace: .random())
/// if update.change == .changed { try writer.record(update.facts(refreshedAt: commit)) }
/// ```
package struct ServerFactsJob: Sendable {
    /// The coordinator.
    private let sender: any RequestSender
    /// Which facts the account may read.
    private let reads: ServerFactReads

    /// A full account's job sending through `sender`: all four documents.
    package init(sender: any RequestSender) {
        self.init(sender: sender, reads: .all)
    }

    /// A job sending through `sender` that reads `reads`.
    package init(sender: any RequestSender, reads: ServerFactReads) {
        self.sender = sender
        self.reads = reads
    }

    /// Fetches the documents for `account` concurrently and merges them into `previous`. A guest reads `/versions` and
    /// `/auth_metadata` only (DC 9.10: `/capabilities` and `/media/config` are not on `guest_access.md`'s list), so its
    /// other facts keep what was known. The reads run as tracked children of the caller's activity (backbone 3.7), so
    /// a manual clock counts them where it counts the caller.
    package func refresh(account: AccountKey, previous: ServerFactValues, trace: TraceID) async -> ServerFactsUpdate {
        let scope = RequestScope.account(account)
        let options = ReadOptions(base: SendOptions(priority: .maintenance, trace: trace))
        let fetched = await withTrackedTaskGroup(in: Activity.current, of: FetchedFact.self) { group in
            group.addTask("net.facts.versions") { .versions(await fetch(GetVersions(), scope: scope, options: options)) }
            group.addTask("net.facts.authMetadata") {
                .authMetadata(await fetch(GetAuthMetadata(), scope: scope, options: options))
            }
            switch reads {
            case .all:
                group.addTask("net.facts.capabilities") {
                    .capabilities(await fetch(GetCapabilities(), scope: scope, options: options))
                }
                group.addTask("net.facts.mediaConfig") {
                    .mediaConfig(await fetch(GetConfigAuthed(), scope: scope, options: options))
                }
            case .versionsAndAuthMetadata:
                break
            }
            var fetched = FetchedFacts()
            while let fact = await group.next() {
                fetched.record(fact)
            }
            return fetched
        }
        let merged = fetched.merged(into: previous)
        return ServerFactsUpdate(
            values: merged, change: merged == previous ? .unchanged : .changed, settlement: fetched.settlement(of: merged))
    }

    /// One read, its failure kept as a value.
    private func fetch<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async -> FactFetch<E.Response> {
        do {
            return .fetched(try await sender.read(endpoint, scope: scope, options: options).value)
        } catch {
            return .failed(error)
        }
    }

    /// The fact after a fetch: a fetched value replaces it; an endpoint the server does not serve makes an
    /// unknown fact `confirmedAbsent` and leaves a known one alone; any other failure changes nothing.
    static func merge<Value: Sendable>(_ fetch: FactFetch<Value>, into previous: Knowledge<Value>) -> Knowledge<Value> {
        switch (fetch, previous) {
        case (.fetched(let value), _):
            return .known(value)
        case (.failed(.rejected(.unrecognized, _)), .known), (.failed(.rejected(.notFound, _)), .known):
            return previous
        case (.failed(.rejected(.unrecognized, _)), _), (.failed(.rejected(.notFound, _)), _):
            return .confirmedAbsent
        case (.failed, _):
            return previous
        }
    }

    /// Whether `failure` may pass by itself, so a read that failed with it is worth asking again: no network path or
    /// connection, an answer lost after sending, a rate limit, a 5xx, a body that did not decode (a captive network's
    /// page), or a token about to be refreshed. A definitive refusal, an ended session, a Fabric bug and a cancellation
    /// are not.
    static func passes(_ failure: NetworkFailure) -> Bool {
        switch failure.failureClass {
        case .connectivity, .outcomeUnknown, .rateLimited, .serverTransient, .protocolViolation, .credentialsRejected:
            true
        case .storageTransient, .storageFull, .sessionEnded, .needsUser, .permanent, .ownershipLost, .storageFatal, .localFault, nil:
            false
        }
    }
}

/// One document's fetch, as a tracked child of `ServerFactsJob.refresh` returns it.
private enum FetchedFact: Sendable {
    /// `/versions`.
    case versions(FactFetch<SupportedVersions>)
    /// `/auth_metadata`.
    case authMetadata(FactFetch<AuthServerMetadata>)
    /// `/capabilities`.
    case capabilities(FactFetch<ServerCapabilities>)
    /// `/media/config`.
    case mediaConfig(FactFetch<MediaConfig>)
}

/// The fetches of one refresh as they arrive; a document the refresh does not read stays unfetched.
private struct FetchedFacts {
    /// `/versions`, once fetched.
    private var versions: FactFetch<SupportedVersions>?
    /// `/auth_metadata`, once fetched.
    private var authMetadata: FactFetch<AuthServerMetadata>?
    /// `/capabilities`, once fetched; never for a guest.
    private var capabilities: FactFetch<ServerCapabilities>?
    /// `/media/config`, once fetched; never for a guest.
    private var mediaConfig: FactFetch<MediaConfig>?

    /// Keeps `fact`.
    mutating func record(_ fact: FetchedFact) {
        switch fact {
        case .versions(let fetch): versions = fetch
        case .authMetadata(let fetch): authMetadata = fetch
        case .capabilities(let fetch): capabilities = fetch
        case .mediaConfig(let fetch): mediaConfig = fetch
        }
    }

    /// `previous` with every fetched document merged in; a document not fetched keeps what was known.
    func merged(into previous: ServerFactValues) -> ServerFactValues {
        ServerFactValues(
            versions: Self.merge(versions, into: previous.versions),
            capabilities: Self.merge(capabilities, into: previous.capabilities),
            mediaConfig: Self.merge(mediaConfig, into: previous.mediaConfig),
            authMetadata: Self.merge(authMetadata, into: previous.authMetadata))
    }

    /// `.awaitingRetry` when a document this refresh read failed for a reason that may pass (`ServerFactsJob.passes`) and
    /// `merged` still does not know it; `.settled` otherwise, also when a failed read kept a value known before.
    func settlement(of merged: ServerFactValues) -> FactsSettlement {
        let waiting = [
            Self.waits(versions, merged: merged.versions), Self.waits(capabilities, merged: merged.capabilities),
            Self.waits(mediaConfig, merged: merged.mediaConfig), Self.waits(authMetadata, merged: merged.authMetadata),
        ]
        return waiting.contains(true) ? .awaitingRetry : .settled
    }

    /// Whether `fetch` failed for a passing reason and left its fact without a value.
    private static func waits<Value: Sendable>(_ fetch: FactFetch<Value>?, merged: Knowledge<Value>) -> Bool {
        guard case .failed(let failure)? = fetch else {
            return false
        }
        switch merged {
        case .known, .confirmedAbsent:
            return false
        case .unknown, .unavailable:
            return ServerFactsJob.passes(failure)
        }
    }

    /// `ServerFactsJob.merge` for a fetch that may not have happened.
    private static func merge<Value: Sendable>(_ fetch: FactFetch<Value>?, into previous: Knowledge<Value>) -> Knowledge<Value> {
        fetch.map { ServerFactsJob.merge($0, into: previous) } ?? previous
    }
}

/// Which server facts an account's refresh reads (ES 1.2.5, DC 9.10).
package enum ServerFactReads: Sendable, Equatable {
    /// `/versions`, `/capabilities`, `/media/config` and `/auth_metadata`: a full account.
    case all
    /// `/versions` and `/auth_metadata` only: a guest.
    case versionsAndAuthMetadata
}

/// The four facts without the commit that recorded them.
package struct ServerFactValues: Sendable, Equatable {
    /// `/versions`.
    package let versions: Knowledge<SupportedVersions>
    /// `/capabilities`.
    package let capabilities: Knowledge<ServerCapabilities>
    /// `/media/config`.
    package let mediaConfig: Knowledge<MediaConfig>
    /// `/auth_metadata`.
    package let authMetadata: Knowledge<AuthServerMetadata>

    /// The values.
    package init(
        versions: Knowledge<SupportedVersions>, capabilities: Knowledge<ServerCapabilities>,
        mediaConfig: Knowledge<MediaConfig>, authMetadata: Knowledge<AuthServerMetadata>
    ) {
        self.versions = versions
        self.capabilities = capabilities
        self.mediaConfig = mediaConfig
        self.authMetadata = authMetadata
    }

    /// The values of persisted facts.
    package init(_ facts: ServerFacts) {
        self.init(
            versions: facts.versions, capabilities: facts.capabilities, mediaConfig: facts.mediaConfig,
            authMetadata: facts.authMetadata)
    }

    /// What a store that never refreshed knows.
    package static let neverFetched = ServerFactValues(
        versions: .unknown(.notYetLoaded), capabilities: .unknown(.notYetLoaded), mediaConfig: .unknown(.notYetLoaded),
        authMetadata: .unknown(.notYetLoaded))
}

/// The result of one refresh.
package struct ServerFactsUpdate: Sendable, Equatable {
    /// The merged values.
    package let values: ServerFactValues
    /// Whether anything differs from what was known, so an unchanged refresh writes nothing.
    package let change: FactsChange
    /// Whether a fact the account still does not know failed for a reason that may pass, so the owner asks again soon.
    package let settlement: FactsSettlement

    /// The persisted form, stamped with the commit that records it.
    package func facts(refreshedAt commit: CommitSeq) -> ServerFacts {
        ServerFacts(
            versions: values.versions, capabilities: values.capabilities, mediaConfig: values.mediaConfig,
            authMetadata: values.authMetadata, refreshedAt: commit)
    }
}

/// Whether a refresh left a fact unknown that is worth asking again (`ServerFactsSchedule.retryDelay`).
package enum FactsSettlement: Sendable, Equatable {
    /// Every fact read is known, confirmed absent, or was refused for good.
    case settled
    /// A fact the account does not know yet failed for a reason that may pass (no network, 5xx, 429, a timeout).
    case awaitingRetry
}

/// Whether a refresh changed the facts.
package enum FactsChange: Sendable, Equatable {
    /// At least one fact differs.
    case changed
    /// Nothing differs.
    case unchanged
}

/// One fetch of a fact.
enum FactFetch<Value: Sendable>: Sendable {
    /// The server answered with the value.
    case fetched(Value)
    /// The read failed.
    case failed(NetworkFailure)
}
