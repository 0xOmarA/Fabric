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
    /// other facts keep what was known.
    package func refresh(account: AccountKey, previous: ServerFactValues, trace: TraceID) async -> ServerFactsUpdate {
        let scope = RequestScope.account(account)
        let options = ReadOptions(base: SendOptions(priority: .maintenance, trace: trace))
        async let versions = fetch(GetVersions(), scope: scope, options: options)
        async let authMetadata = fetch(GetAuthMetadata(), scope: scope, options: options)
        let capabilities: Knowledge<ServerCapabilities>
        let mediaConfig: Knowledge<MediaConfig>
        switch reads {
        case .all:
            async let fetchedCapabilities = fetch(GetCapabilities(), scope: scope, options: options)
            async let fetchedMediaConfig = fetch(GetConfigAuthed(), scope: scope, options: options)
            capabilities = Self.merge(await fetchedCapabilities, into: previous.capabilities)
            mediaConfig = Self.merge(await fetchedMediaConfig, into: previous.mediaConfig)
        case .versionsAndAuthMetadata:
            capabilities = previous.capabilities
            mediaConfig = previous.mediaConfig
        }
        let merged = ServerFactValues(
            versions: Self.merge(await versions, into: previous.versions), capabilities: capabilities, mediaConfig: mediaConfig,
            authMetadata: Self.merge(await authMetadata, into: previous.authMetadata))
        return ServerFactsUpdate(values: merged, change: merged == previous ? .unchanged : .changed)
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

    /// The persisted form, stamped with the commit that records it.
    package func facts(refreshedAt commit: CommitSeq) -> ServerFacts {
        ServerFacts(
            versions: values.versions, capabilities: values.capabilities, mediaConfig: values.mediaConfig,
            authMetadata: values.authMetadata, refreshedAt: commit)
    }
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
