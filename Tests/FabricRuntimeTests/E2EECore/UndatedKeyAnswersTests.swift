import FabricAPI
import FabricCore
@testable import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Synchronization
import Testing

/// Key answers without a readable `Date` (a proxy that drops or doubles the header): a fallback key's supersession, the
/// expiry of superseded fallback keys and a device list's validation are stamped on the account's clock, the Mac's
/// standing in while no answer told the server's time, so an old fallback private key does not stay for ever and a
/// list is measured for its seven-day revalidation (EI 1.13, 1.14; E9).
@Suite(.scratchDirectory)
struct UndatedKeyAnswersTests {
    /// The Mac's clock at the start of each test.
    static let macStart = MacClock.reference

    /// An undated upload that publishes a new fallback key supersedes the published one at the stand-in's time, and a
    /// sync batch without a `Date` an hour and a second later removes it.
    @Test func undatedFallbackUploadSupersedesTheOldKeyWhichThenExpires() async throws {
        // Arrange
        let time = ManualTimeSource(macStart: Self.macStart)
        let clock = ObservedHomeserverClock(time: time.timeSource)
        clock.observeUndated()
        let unit = try await CoreUnitStore.make(clock: clock)
        let kind = UploadKeysKind(device: unit.own, sender: UnreachableServer(), custody: OpenCustody(), clock: clock)
        let next = IntentID.random()
        let old = try await Self.publishedFallback(in: unit, then: next)

        // Act
        try await unit.write { txn throws(StoreFailure) in
            _ = try kind.record(
                .upload, .stored(UploadKeysOutcome(signedCount: 50, serverDate: .unknown(.notReportedByServer))),
                UploadKeysPayload(purpose: .replenish(.rotate), stage: .frozen(FrozenUpload(batch: next, body: Self.fallbackBody, output: .noOutboundOutput))),
                in: &txn)
        }
        let superseded = try await Self.phase(of: old, in: unit)
        await time.advance(by: PreKeyRetention.fallbackGrace + .seconds(1))
        try await unit.write { txn throws(StoreFailure) in
            try unit.ingest.applyKeyMetadata(Self.metadata, context: Self.undatedBatch, in: &txn)
        }
        let afterGrace = try await Self.phase(of: old, in: unit)

        // Assert
        #expect(superseded == .superseded(at: Self.macStart))
        #expect(afterGrace == nil)
    }

    /// A device list from an undated `/keys/query` answer is validated at the stand-in's time, so seven days later it is
    /// due for revalidation.
    @Test func listFromAnUndatedQueryIsStampedAndDueAfterSevenDays() async throws {
        // Arrange
        let time = ManualTimeSource(macStart: Self.macStart)
        let clock = ObservedHomeserverClock(time: time.timeSource)
        clock.observeUndated()
        let unit = try await CoreUnitStore.make()
        let bob = try UserId("@bob:fabric.test")
        let batch = try await unit.write { txn throws(StoreFailure) -> [PendingQuery] in
            _ = try TrackedUserStore.track(bob, nid: try txn.intern(bob), in: &txn)
            return try TrackedUserStore.pendingQueries(limit: 10, in: txn)
        }
        let kind = QueryKeysKind(device: unit.own, sender: UndatedKeysServer(time: time.timeSource), changes: .serverChanges, answers: UnheardListAnswers(), clock: clock)
        let payload = QueryKeysPayload(phase: .querying(batch))

        // Act
        let response = try await kind.runRemote(.query, payload, trace: TraceID.random())
        try await unit.write { txn throws(StoreFailure) in _ = try kind.record(.query, response, payload, in: &txn) }
        let record = try await unit.read { txn throws(StoreFailure) -> TrackedUserLookup in
            guard case .interned(let nid) = try txn.lookup(bob) else { return .confirmedAbsent }
            return try TrackedUserStore.user(nid, in: txn)
        }

        // Assert
        guard case .found(let tracked) = record else {
            Issue.record("Bob is not tracked: \(record)")
            return
        }
        #expect(tracked.validation == .at(Self.macStart))
        #expect(DeviceListReadiness.needsRevalidation(tracked.validation, now: Self.macStart.advanced(by: DeviceListReadiness.revalidation + .seconds(1))))
    }

    /// The body of an upload that carries a fallback key.
    static let fallbackBody: JSONValue = ["fallback_keys": ["signed_curve25519:AAAAAQ": "key"]]

    /// A sync batch's key metadata that changes nothing but lets the expiry run.
    static let metadata = KeyMetadata(deviceLists: .unknown(.notReportedByServer), oneTimeKeyCounts: .unknown(.notReportedByServer), unusedFallbackKeyTypes: .known(["signed_curve25519"]))

    /// An incremental batch whose answer carried no readable `Date`, its to-device backlog drained.
    static var undatedBatch: IngestContext {
        IngestContext(
            continuity: .incremental(since: try! SyncToken("s1")), nextBatch: try! SyncToken("s2"), issuedAtCommit: try! CommitSeq(0),
            serverTime: .unknown(.notReportedByServer), toDeviceCount: 0)
    }

    /// Creates the account, publishes one batch with a fallback key, generates the next batch `next` with a new
    /// fallback key, and returns the published fallback key's ID.
    static func publishedFallback(in unit: CoreUnitStore, then next: IntentID) async throws -> PreKeyId? {
        let keys = KeyMaintenance(creator: unit.creator)
        let own = unit.own
        return try await unit.write { txn throws(StoreFailure) -> PreKeyId? in
            _ = try keys.createAccount(for: own, in: &txn)
            guard case .found(let account) = try OlmAccountStore.account(in: txn) else { return nil }
            let first = IntentID.random()
            _ = try KeyBatchGeneration.generate(UploadPlan(oneTimeKeys: 0, fallback: .include, deviceKeys: .include), account: account, device: own, batch: first, in: &txn)
            try PreKeyStore.markPublished(batch: first, now: ServerInstant(milliseconds: 1), in: &txn)
            let published = try PreKeyStore.keys(.fallback, state: .published, in: txn).first?.id
            guard case .found(let current) = try OlmAccountStore.account(in: txn) else { return nil }
            _ = try KeyBatchGeneration.generate(UploadPlan(oneTimeKeys: 0, fallback: .include, deviceKeys: .omit), account: current, device: own, batch: next, in: &txn)
            return published
        }
    }

    /// The phase of key `id`, nil once removed.
    static func phase(of id: PreKeyId?, in unit: CoreUnitStore) async throws -> PreKeyPhase? {
        guard let id else { return nil }
        return try await unit.read { txn throws(StoreFailure) -> PreKeyPhase? in
            guard case .found(let key) = try PreKeyStore.key(id, in: txn) else { return nil }
            return key.record.phase
        }
    }
}

/// A homeserver that answers `/keys/query` with no device for anyone and no `Date` header, and refuses the rest; its
/// answers are received at `time`'s now.
struct UndatedKeysServer: RequestSender {
    /// The clocks that stamp the receipts.
    let time: TimeSource

    /// Answers `/keys/query`.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        guard endpoint is DeviceKeysQuery else {
            throw .rejected(.forbidden, status: 403)
        }
        let body = Array(#"{"device_keys":{},"failures":{}}"#.utf8)
        let value: E.Response
        do throws(ResponseDecodingError) {
            value = try E.decode(HTTPResponse(status: 200, headers: ResponseHeaders(fields: []), body: .memory(body)))
        } catch {
            throw .protocolViolation(error)
        }
        return Received(value: value, receivedAt: time.continuousNow, serverDate: .unknown(.notReportedByServer), trace: RequestTrace(id: options.trace, attempt: 1))
    }

    /// As `send`.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }
}
