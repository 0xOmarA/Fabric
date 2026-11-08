internal import FabricAPI
internal import FabricCore
internal import FabricJSON
internal import FabricNet
internal import Foundation

/// The FabricNet scenario of ES-B10 (`net.coordinator`): the coordinator's own cost per request, admission
/// and classification included, over a transport that answers at once (ES 1.10).
package enum NetScenarios {
    /// The scenario.
    package static func all() throws(BenchCatalogError) -> [any BenchScenario] {
        [try NetCoordinatorOverhead()]
    }
}

/// One keyed read through the whole pipeline (connectivity gate, pauses, breakers, negative cache, single
/// flight, slot, credentials, exchange, deadline watch, classification, decode, recording) against a
/// transport that answers in the same call. Budget: p99 within 50 µs (ES-B10).
package struct NetCoordinatorOverhead: BenchScenario {
    /// `net.coordinator`.
    package let name: ScenarioName
    /// Reported against a p99 of 50 µs.
    package let budget: Budget?
    /// Enough runs for a stable p99 of a microsecond-scale operation.
    package let plan: MeasurementPlan
    /// The coordinator under measurement.
    private let coordinator: RequestCoordinator
    /// Its only account.
    private let account: AccountKey

    /// The scenario with its budget and coordinator.
    package init() throws(BenchCatalogError) {
        name = try ScenarioName.declared("net.coordinator")
        budget = try Budget.declared(.p99, limit: .microseconds(50))
        /* Fixed positive counts are always valid; the standard plan is only the type's required fallback. */
        plan = (try? MeasurementPlan(warmups: 200, measuredRuns: 5_000)) ?? .standard
        do {
            account = try AccountKey("0123456789abcdef0123456789abcdef")
        } catch {
            throw .invalidAccount(error)
        }
        let homeserver = (try? HomeserverURL(validating: "https://bench.fabric.test")) ?? .secure(BenchTransport.fallbackURL)
        coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: BenchAccounts(homeserver: homeserver), credentials: BenchCredentials(), transport: BenchTransport(),
                time: .system, spill: .memoryOnly))
    }

    /// Reads the capabilities once and checks the answer decoded.
    package func iterate() async throws(BenchFailure) {
        do {
            let received = try await coordinator.read(
                GetCapabilities(), scope: .account(account), options: ReadOptions(base: SendOptions(priority: .visible, trace: Self.trace)))
            guard received.value.changePassword != nil else {
                throw BenchFailure.iteration(.unexpectedCount(expected: 1, actual: 0))
            }
        } catch {
            throw .iteration(.unexpectedCount(expected: 1, actual: 0))
        }
    }

    /// The trace every run carries.
    private static let trace = TraceID.random()
}

/// A transport whose server answers every request in the same call.
private struct BenchTransport: HTTPTransport {
    /// The answer.
    private static let body = Array(#"{"capabilities":{"m.change_password":{"enabled":true}}}"#.utf8)

    /// A URL that always parses, behind the validated bench homeserver.
    static let fallbackURL = URL(filePath: "/")

    /// Answers at once.
    func start(_ request: TransportRequest, observer: any TransportObserver) -> any TransportHandle {
        observer.transportReceivedHead()
        observer.transportReceived(byteCount: Self.body.count)
        observer.transportFinished(
            .response(TransportResponse(status: 200, headers: ResponseHeaders(fields: []), body: .memory(Self.body))))
        return BenchHandle()
    }

    /// Nothing to flush.
    func flushConnections() async {}
}

/// A handle with nothing to cancel.
private struct BenchHandle: TransportHandle {
    /// Nothing to cancel: the exchange completed when it started.
    func cancel() {}
}

/// The bench account's homeserver.
private struct BenchAccounts: AccountEndpoints {
    /// The homeserver.
    let homeserver: HomeserverURL

    /// Every account lives there.
    func homeserver(of account: AccountKey) async -> HomeserverLookup {
        .found(homeserver)
    }
}

/// A token that never changes.
private struct BenchCredentials: CredentialSource {
    /// The token.
    func current(for account: AccountKey) async -> CredentialRead {
        .token(AccessToken("bench-token"), .initial, .member)
    }

    /// Never rejected here.
    func tokenRejected(_ rejection: TokenRejection) async -> CredentialRecovery {
        .waitForOwner
    }

    /// Never changes.
    func generationChanges(_ account: AccountKey) -> TrackedStream<CredentialGeneration> {
        let changes = TrackedStream<CredentialGeneration>.makeStream()
        changes.continuation.finish()
        return changes.stream
    }
}
